import CryptoKit
import Foundation
import GTCore
import GTPhoneLink
import ImageIO
import Observation
import UniformTypeIdentifiers

/// Where the link keeps its files and secrets. Tests give a temporary folder and a store in memory.
public struct PhonePlace: Sendable {
    /// The certificate, and captures on their way into a project.
    public var folder: URL
    /// The paired phones and the certificate's passphrase.
    public var store: any PhoneLinkStore
    /// Tests listen on this Mac only.
    var adjust: @Sendable (inout PhoneLinkHost.Configuration) -> Void = { _ in }

    public init(folder: URL, store: any PhoneLinkStore) { self.folder = folder; self.store = store }
    public static let standard = PhonePlace(folder: .applicationSupportDirectory.appending(path: "GameTools/PhoneLink", directoryHint: .isDirectory),
                                            store: KeychainPhoneLinkStore(service: "io.github.theisegoria.gametools.phone-link"))
}

/// The Mac's side of the iPhone app: what a paired phone may see and do in the open projects. One for the whole app, and off until a person turns it on.
@MainActor @Observable public final class PhoneHost {
    enum State: Equatable { case off, starting, listening, failed(String) }
    struct Phone: Identifiable, Equatable {
        let id, name: String
        let pairedAt: Date
        var lastSeen: Date?
        var isConnected = false
    }
    /// A phone that showed the code, and now needs a yes at the Mac.
    struct Asking: Identifiable, Equatable { let id = UUID(); let phone, name: String }
    struct ShownCode { let picture: CGImage; let expires: Date }

    static let allowedKey = "allowPairedPhones"

    private(set) var state = State.off
    private(set) var phones: [Phone] = []
    /// What went wrong with the list of phones, beside `state`.
    private(set) var problem: String?
    private(set) var isAllowed: Bool
    private(set) var asking: Asking?
    private(set) var code: ShownCode?
    /// The phone that was paired while the sheet was open.
    private(set) var justPaired: String?
    private(set) var isPairing = false
    /// Captures that no project took. They stay in the inbox until a person looks at them.
    private(set) var hasLeftovers = false
    /// For tests.
    @ObservationIgnored private(set) var port: UInt16 = 0
    @ObservationIgnored private(set) var link: PhoneLinkHost?

    @ObservationIgnored private let app: AppState
    @ObservationIgnored private let place: PhonePlace
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var mac = UUID()
    @ObservationIgnored private var turn: Task<Void, Never>?
    @ObservationIgnored private var news: Task<Void, Never>?
    @ObservationIgnored private var answer: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var accepted: String?
    @ObservationIgnored private var removed: Set<String> = []
    @ObservationIgnored private var seen: [String: Date] = [:]
    /// Captures on their way, by the path of their folder, and the project that was in front when they began.
    @ObservationIgnored private var arriving: [String: Arrival] = [:]
    /// The names they will get, by the path of their holder.
    @ObservationIgnored private var names: [String: String] = [:]
    struct Arrival {
        let holder: URL, item: URL
        let project: String
        /// Where the link puts a capture that is one file, before it gets its own name.
        var sent: URL?
    }

    public init(app: AppState, place: PhonePlace = .standard, defaults: UserDefaults = .standard) {
        self.app = app; self.place = place; self.defaults = defaults
        isAllowed = defaults.bool(forKey: Self.allowedKey)
    }

    // MARK: On and off

    /// At launch. It listens only when a person allowed it earlier.
    public func begin() { if isAllowed { change() } }

    func allow(_ on: Bool) {
        isAllowed = on
        defaults.set(on, forKey: Self.allowedKey)
        if !on { endPairing() }
        change()
    }

    /// Each change waits for the one before, so that a quick off and on can't leave the wrong one.
    private func change() {
        let before = turn
        turn = Task {
            await before?.value
            if isAllowed { await start() } else { await stop() }
        }
    }
    /// Until the last change is through.
    func settle() async { await turn?.value }

    private func start() async {
        guard state != .listening else { return }
        state = .starting
        do {
            let link = try await prepared()
            port = try await link.start()
            state = .listening
            watch()
        } catch { state = .failed(Self.words(error)) }
        await refresh()
    }

    private func stop() async {
        news?.cancel(); news = nil
        await link?.stop()
        port = 0
        state = .off
        await refresh()
    }

    /// The link with its certificate, not listening yet. The first time, making the certificate takes a moment.
    private func prepared() async throws -> PhoneLinkHost {
        if let link { return link }
        let place = place
        let (identity, mac) = try await Task.detached(priority: .userInitiated) {
            let identity = try HostIdentity.loadOrCreate(folder: place.folder, store: place.store)
            if let saved = try place.store.read("mac-id"), let id = UUID(uuidString: String(decoding: saved, as: UTF8.self)) { return (identity, id) }
            let id = UUID()
            try place.store.write(Data(id.uuidString.utf8), item: "mac-id")
            return (identity, id)
        }.value
        self.mac = mac
        seen = (try? place.store.read("last-seen")).flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:]
        var configuration = PhoneLinkHost.Configuration(mac: mac, name: Host.current().localizedName ?? "Mac")
        place.adjust(&configuration)
        let made = PhoneLinkHost(identity: identity, configuration: configuration, store: place.store, delegate: self)
        link = made
        tidyInbox()
        return made
    }

    /// For the list in Settings while the link is off. It makes nothing new: without an earlier start there are no phones.
    func showPhones() async {
        await turn?.value
        if link == nil {
            guard (try? place.store.read("mac-id")) != nil else { return }
            do { _ = try await prepared() } catch { problem = Self.words(error); return }
        }
        await refresh()
    }

    /// A new certificate. Every phone must pair again. For when the old one can't be read.
    func resetPairing() {
        endPairing()
        let before = turn
        turn = Task {
            await before?.value
            await stop()
            for phone in phones { try? await link?.remove(phone.id) }
            link = nil
            do {
                let place = place
                try await Task.detached { try HostIdentity.reset(folder: place.folder, store: place.store) }.value
                problem = nil
                let link = try await prepared()
                for phone in try await link.phones() { try await link.remove(phone.id) }
            } catch { problem = Self.words(error) }
            if isAllowed { await start() } else { await refresh() }
        }
    }

    // MARK: Phones

    private func refresh() async {
        guard let link else { phones = []; return }
        let connected = await link.connectedPhones()
        do {
            let all = try await link.phones()
            let before = Set(phones.filter(\.isConnected).map(\.id)), ids = Set(all.map(\.id))
            // Those that are here, and those that have just left.
            for id in connected.union(before) where ids.contains(id) && connected.symmetricDifference(before).contains(id) { seen[id] = .now }
            seen = seen.filter { ids.contains($0.key) }
            let next = all.sorted { $0.pairedAt > $1.pairedAt }.map {
                Phone(id: $0.id, name: $0.name, pairedAt: $0.pairedAt, lastSeen: seen[$0.id], isConnected: connected.contains($0.id))
            }
            if next != phones {
                phones = next
                if let data = try? JSONEncoder().encode(seen) { try? place.store.write(data, item: "last-seen") }
            }
            problem = nil
        } catch { problem = Self.words(error) }
        if let accepted, connected.contains(accepted), let phone = phones.first(where: { $0.id == accepted }) {
            self.accepted = nil
            justPaired = phone.name
            code = nil
        }
    }

    func remove(_ phone: Phone) async {
        // From this moment on, also for what it asked a moment ago.
        removed.insert(phone.id)
        do { try await link?.remove(phone.id) } catch { problem = Self.words(error); return }
        await refresh()
    }

    // MARK: Pairing

    /// Shows a new code. Codes shown before are useless then.
    func newCode() async {
        isPairing = true
        justPaired = nil
        code = nil
        await turn?.value
        guard isPairing, let link, state == .listening else { return }
        await link.cancelPairingCodes()
        let made = await link.newPairingCode(), expires = Date.now.addingTimeInterval(PhoneLink.pairingSeconds)
        guard isPairing else { return await link.cancelPairingCodes() }
        code = (try? made.encoded()).flatMap(QRPicture.make).map { ShownCode(picture: $0, expires: expires) }
        if code == nil { problem = String(localized: "The pairing code could not be drawn.") }
    }

    func endPairing() {
        guard isPairing else { return }
        isPairing = false
        code = nil
        justPaired = nil
        if let asking { decide(asking.id, false) }
        Task { [link] in await link?.cancelPairingCodes() }
    }

    func decide(_ id: Asking.ID, _ yes: Bool) {
        guard let asking, asking.id == id else { return }
        self.asking = nil
        if yes { accepted = asking.phone; removed.remove(asking.phone) }
        answer?.resume(returning: yes)
        answer = nil
    }

    // MARK: News

    private struct News: Equatable, Sendable {
        var project: ProjectSummary?
        /// Changes with a new version or picture, which the summary doesn't show.
        var versions: [String: String] = [:]
        var jobs: [String: [JobSummary]] = [:]
    }

    /// Tells the phones what changed while they are connected.
    private func watch() {
        news?.cancel()
        news = Task { [weak self] in
            var last: News?
            for await next in Observations({ @MainActor [weak self] in self?.current() ?? News() }) {
                guard !Task.isCancelled, let link = self?.link else { return }
                defer { last = next }
                guard let last, last != next else { continue }
                if last.project != next.project || last.versions != next.versions { await link.send(.projectChanged(project: next.project?.id ?? "")) }
                for (project, jobs) in next.jobs {
                    let before = last.jobs[project] ?? []
                    for job in jobs where !before.contains(job) { await link.send(.jobChanged(project: project, job: job)) }
                }
            }
        }
    }

    private func current() -> News {
        var news = News()
        if let front {
            news.project = summary(front)
            for asset in front.model.assets { news.versions[asset.id] = (front.records[asset.id]?.sha256 ?? "") + (asset.picture == nil ? "" : "+") }
        }
        for session in open { news.jobs[id(of: session)] = session.model.jobs.map(Self.summary) }
        return news
    }

    // MARK: Projects

    private var open: [ProjectSession] { app.sessions.filter { !$0.isLeaving } }
    /// The one whose window was in front last.
    var front: ProjectSession? { open.max { $0.lastInFront < $1.lastInFront } }

    /// Says nothing about the folder. Two copies of a project have the same id in project.json, so that one can't tell them apart.
    func id(of session: ProjectSession) -> String {
        SHA256.hash(data: Data("\(mac.uuidString)\0\(session.root.path(percentEncoded: false))".utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func session(_ project: String) throws -> ProjectSession {
        guard isAllowed else { throw PhoneLinkError(.closed, "This Mac no longer allows iPhones.") }
        guard let found = open.first(where: { id(of: $0) == project }) else { throw PhoneLinkError(.failed, "This project is not open on the Mac any more.") }
        return found
    }

    private func summary(_ session: ProjectSession) -> ProjectSummary {
        ProjectSummary(id: id(of: session), name: session.model.projectName, assets: session.model.assets.map {
            AssetSummary(id: $0.id, name: $0.name, kind: $0.kind, tool: $0.tool, state: $0.state.rawValue)
        })
    }

    private static func summary(_ job: JobStatus) -> JobSummary {
        JobSummary(id: job.id, title: job.request.resultName, tool: job.request.tool, state: job.state.rawValue,
                   needsApproval: job.state == .waitingForApproval, progress: job.progress, message: job.error?.message ?? job.message)
    }

    /// An asset the project itself may read now.
    private func record(_ asset: String, _ session: ProjectSession) throws -> Asset {
        guard let record = session.records[asset] else { throw PhoneLinkError(.failed, "This asset is not in the project any more.") }
        guard session.store.isAllowed(record) else {
            throw PhoneLinkError(.failed, "This file is outside the project, and nobody on the Mac has allowed the project to read it.")
        }
        return record
    }

    // MARK: Jobs

    private func waiting(_ job: Int, _ session: ProjectSession) async throws -> JobStatus {
        let status = try await session.center.job(job)
        guard status.state == .waitingForApproval else { throw PhoneLinkError(.failed, "This job doesn't wait for approval any more.") }
        return status
    }

    private static func hash(_ request: JobRequest) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return SHA256.hash(data: try encoder.encode(request)).map { String(format: "%02x", $0) }.joined()
    }

    private func description(_ status: JobStatus, _ session: ProjectSession) async throws -> JobDescription {
        typealias Line = JobDescription.Line
        let request = status.request, command = session.environment.registry.command(request.command)
        // The same words as beside a finished asset. A file outside the project shows only its name.
        let shown = AssetFacts.origin(Origin(command: request.command, settings: request.input, sources: request.sources), command: command) { session.records[$0]?.name }
        var lines = [Line(name: String(localized: "Project"), value: session.model.projectName),
                     Line(name: String(localized: "What it does"), value: command.map { tr($0.summary) } ?? request.command)]
        lines += request.sources.map { Line(name: shown.roles[$0.asset] ?? $0.role, value: session.records[$0.asset]?.name ?? $0.asset) }
        if let old = await session.center.replacement(of: status.id) {
            lines.append(Line(name: String(localized: "Takes the place of"), value: session.records[old.asset]?.name ?? old.asset))
        }
        lines += shown.settings.map { Line(name: $0.label, value: $0.value) }
        lines.append(Line(name: String(localized: "Longest time on the GPU"),
                          value: Duration.seconds(request.timeLimit).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))))
        lines.append(Line(name: String(localized: "Space on disk"), value: request.diskEstimate.formatted(.byteCount(style: .file))))
        let caller = switch request.caller {
        case .hand: String(localized: "A person at the Mac")
        case .agent: String(localized: "An agent")
        case .cli: String(localized: "The command line")
        }
        lines.append(Line(name: String(localized: "Asked for by"), value: caller))
        // A training that starts meanwhile makes this another question, so the phone has to ask again.
        if request.lane == .gpu, let warning = await ProjectSession.trainingWarning() { lines.append(Line(name: String(localized: "Please note"), value: warning)) }
        return JobDescription(title: request.resultName, lines: lines, requestSHA256: try Self.hash(request))
    }

    /// Runs a command as the window's own buttons do. What goes wrong is told on the phone, not in the Mac's window.
    private func act(_ name: String, _ job: Int, _ session: ProjectSession) async throws {
        let answer = await session.run(name, input: ["job": .int(job)])
        if let error = answer.error { throw error }
    }

    // MARK: Captures

    private var inbox: URL { place.folder.appending(path: "Inbox", directoryHint: .isDirectory) }

    /// The importer for what the phone calls "groundscan", "face-capture" or "io.github.theisegoria.lightreference".
    static func importer(for kind: String, in registry: CommandRegistry) -> CaptureImporter? {
        let word = (kind.split(separator: ".").last ?? "").lowercased().filter { $0.isLetter || $0.isNumber }
        return registry.captures.first { $0.fileExtension.lowercased() == word }
    }

    /// A name from outside, fit for one file.
    static func fileName(_ name: String) -> String {
        let kept = String(String.UnicodeScalarView(name.unicodeScalars.map { scalar in
            [.control, .format, .lineSeparator, .paragraphSeparator].contains(scalar.properties.generalCategory) || "/:\\".unicodeScalars.contains(scalar) ? " " : scalar
        }))
        let short = kept.trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespacesAndNewlines)).prefix(60)
        return short.isEmpty ? String(localized: "Phone Capture") : String(short)
    }

    /// A place in the inbox that nothing else uses. The file name is free in the project, because the asset gets it.
    func arrival(named name: String, for importer: CaptureImporter, in session: ProjectSession) throws -> Arrival {
        let fm = FileManager.default
        // Also the names of captures that are still on their way. A transfer that broke off has left its place empty.
        let coming = names.filter { (try? fm.contentsOfDirectory(atPath: $0.key).isEmpty) == false }.map(\.value)
        let taken = session.records.values.filter { $0.kind == importer.kind }.map(\.name) + coming
        let holder = inbox.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: holder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let free = ProjectSession.freeName(Self.fileName(name), taken: taken)
        names[holder.path] = free
        let item = holder.appending(path: "\(free).\(importer.fileExtension)")
        return Arrival(holder: holder, item: item, project: id(of: session))
    }

    /// Imports it as a dropped file is imported: one step that can be undone. A capture that no project takes stays in the inbox.
    @discardableResult func take(_ arrival: Arrival, from sender: String) -> Task<Bool, Never>? {
        guard let session = open.first(where: { id(of: $0) == arrival.project }), let work = session.importFiles([arrival.item]) else {
            hasLeftovers = true
            names[arrival.holder.path] = nil
            return nil
        }
        session.addEvent(String(localized: "Received \(arrival.item.deletingPathExtension().lastPathComponent) from \(sender)"), command: "asset.import", caller: .hand)
        return Task {
            let isIn = await work.value
            names[arrival.holder.path] = nil
            if isIn { try? FileManager.default.removeItem(at: arrival.holder) } else { hasLeftovers = true }
            return isIn
        }
    }

    func showLeftovers() {
        FilePanels.showInFinder([inbox])
        hasLeftovers = false
    }

    /// Transfers that broke off leave an empty place behind. Another copy of the app may be receiving now, so only old ones go.
    private func tidyInbox() {
        let fm = FileManager.default, old = Date.now.addingTimeInterval(-86_400)
        for holder in (try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: [.creationDateKey])) ?? [] where UUID(uuidString: holder.lastPathComponent) != nil {
            let isEmpty = (try? fm.contentsOfDirectory(at: holder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles))?.isEmpty == true
            if !isEmpty { hasLeftovers = true } else if let made = try? holder.resourceValues(forKeys: [.creationDateKey]).creationDate, made < old { try? fm.removeItem(at: holder) }
        }
    }

    static func words(_ error: any Error) -> String {
        if let error = error as? PhoneLinkError { return tr(error.message) }
        return ProjectSession.words(error)
    }
}

// MARK: - What a phone asks for

extension PhoneHost: PhoneLinkHostDelegate {
    public func confirmPairing(name: String, id: PairedPhone.ID) async -> Bool {
        guard isAllowed, isPairing, asking == nil else { return false }
        let question = Asking(phone: id, name: name)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(returning: false) }
                answer = continuation
                asking = question
            }
        } onCancel: { Task { @MainActor in self.decide(question.id, false) } }
    }

    public func project() async throws -> ProjectSummary {
        guard isAllowed, let front else { throw PhoneLinkError(.failed, "No project is open on the Mac.") }
        return summary(front)
    }

    public func picture(ofAsset asset: String, inProject project: String) async throws -> AssetPicture {
        let session = try session(project)
        _ = try record(asset, session)
        guard let picture = session.model.asset(asset)?.picture, let data = await Self.small(picture) else { throw PhoneLinkError(.failed, "This asset has no picture.") }
        return try AssetPicture(data: data)
    }

    /// At most 512 pixels, as a PNG.
    @concurrent private nonisolated static func small(_ picture: CGImage, side: Int = 512) async -> Data? {
        let scale = min(1, Double(side) / Double(max(picture.width, picture.height, 1)))
        let width = max(1, Int(Double(picture.width) * scale)), height = max(1, Int(Double(picture.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        guard let image = context.makeImage(), let file = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, image, nil)
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }

    public func file(ofAsset asset: String, inProject project: String) async throws -> URL {
        let session = try session(project), record = try record(asset, session)
        // The store gives a path that doesn't exist when a link has taken the place of the file or of a folder on the way.
        let url = session.store.url(of: record), values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
        if values?.isDirectory == true { throw PhoneLinkError(.failed, "This asset is a folder. Only assets that are one file can be sent to an iPhone.") }
        guard values?.isRegularFile == true else { throw PhoneLinkError(.failed, "The file of this asset can't be read.") }
        return url
    }

    public func jobs(inProject project: String) async throws -> [JobSummary] {
        try await session(project).center.jobs().sorted { $0.id > $1.id }.map { job in
            var job = job
            job.error = job.error?.inWords
            return Self.summary(job)
        }
    }

    public func cancelJob(_ job: Int, inProject project: String) async throws { try await act("job.cancel", job, session(project)) }

    public func declineJob(_ job: Int, inProject project: String) async throws {
        let session = try session(project), status = try await waiting(job, session)
        try await act("job.cancel", job, session)
        session.addEvent(String(localized: "Declined on an iPhone: \(status.request.resultName)"), command: "job.cancel", caller: .hand)
    }

    public func describeJob(_ job: Int, inProject project: String) async throws -> JobDescription {
        let session = try session(project)
        return try await description(waiting(job, session), session)
    }

    /// The same as the Approve button, for this one job. It never allows anything for the session.
    public func approveJob(_ job: Int, inProject project: String, as description: JobDescription, by phone: PairedPhone) async throws {
        let session = try session(project), changed = PhoneLinkError(.failed, "The job changed in the meantime, so nothing was approved. Open it again.")
        let asked = try await waiting(job, session)
        guard try await self.description(asked, session) == description else { throw changed }
        guard isAllowed, !removed.contains(phone.id) else { throw PhoneLinkError(.notPaired, "This Mac does not know this phone, or removed it. Pair again with a new code.") }
        // The approval holds for this request only. The job center compares it again in the same step.
        do { _ = try await session.center.approve(job, expecting: asked.request) } catch let error as CommandError where error.code == "job.changed" { throw changed }
        await session.refreshNow()
        session.addEvent(String(localized: "Approved from \(phone.name): \(description.title)"), command: "job.approve", caller: .hand)
    }

    public func destination(for capture: CaptureOffer, from phone: PairedPhone) async throws -> URL {
        guard isAllowed, let session = front else { throw PhoneLinkError(.failed, "No project is open on the Mac. Open the one this capture is for, then send it again.") }
        guard let importer = Self.importer(for: capture.kind, in: session.environment.registry) else {
            throw PhoneLinkError(.failed, "Game Tools on this Mac can't import this kind of capture.")
        }
        let id = capture.id.uuidString.lowercased()
        guard !session.records.values.contains(where: { $0.origin?.settings["capture"]?.stringValue?.lowercased() == id }) else {
            throw PhoneLinkError(.alreadyThere, "This capture is already in the project.")
        }
        var arrival = try arrival(named: capture.name, for: importer, in: session)
        guard !importer.isFolder else {
            arriving[arrival.item.path] = arrival
            return arrival.item
        }
        // The capture is one file, and it comes in a folder of its own. Its name on the phone doesn't matter.
        guard capture.files.count == 1, let file = capture.files.first else { throw PhoneLinkError(.failed, "This kind of capture must be a single file.") }
        let folder = arrival.holder.appending(path: "Sent", directoryHint: .isDirectory)
        arrival.sent = folder.appending(path: file.path)
        arriving[folder.path] = arrival
        return folder
    }

    public func received(_ capture: CaptureOffer, at folder: URL, from phone: PairedPhone) async {
        guard let arrival = arriving.removeValue(forKey: folder.path) else { return }
        if let sent = arrival.sent {
            do { try FileManager.default.moveItem(at: sent, to: arrival.item) } catch { hasLeftovers = true; return }
        }
        // The phone is not kept waiting: making an asset from a capture can take longer than it waits for an answer.
        take(arrival, from: phone.name)
    }

    public func phonesChanged() async { await refresh() }

    public func stopped(_ error: PhoneLinkError) async {
        news?.cancel(); news = nil
        port = 0
        if isAllowed { state = .failed(Self.words(error)) }
        endPairing()
    }
}
