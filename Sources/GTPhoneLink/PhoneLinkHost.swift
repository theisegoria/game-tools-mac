import Foundation
import Network

/// What the Mac app does for a phone. Every call comes from a paired phone, except `confirmPairing`.
/// A `PhoneLinkError` or any error with a description of its own is shown on the phone; other errors become a general sentence.
public protocol PhoneLinkHostDelegate: Sendable {
    /// Asks the person at the Mac whether this phone may pair. `id` is the one it will have. The task is cancelled when the time is up.
    func confirmPairing(name: String, id: PairedPhone.ID) async -> Bool

    func project() async throws -> ProjectSummary
    func picture(ofAsset asset: String, inProject project: String) async throws -> AssetPicture
    /// A single file that the phone may read. It is sent under its own name.
    func file(ofAsset asset: String, inProject project: String) async throws -> URL

    func jobs(inProject project: String) async throws -> [JobSummary]
    func cancelJob(_ job: Int, inProject project: String) async throws
    func declineJob(_ job: Int, inProject project: String) async throws
    /// The job as it stands now, or an error when it doesn't wait for approval. The same request must always give the same description.
    func describeJob(_ job: Int, inProject project: String) async throws -> JobDescription
    /// Called only after a person confirmed exactly this description on the phone. Compare `requestSHA256` again in the step that starts the job.
    func approveJob(_ job: Int, inProject project: String, as description: JobDescription, by phone: PairedPhone) async throws

    /// Where the capture's folder will go. It must not exist yet. The files are collected next to it, in a hidden folder.
    func destination(for capture: CaptureOffer, from phone: PairedPhone) async throws -> URL
    /// The capture is complete, checked and in place.
    func received(_ capture: CaptureOffer, at folder: URL, from phone: PairedPhone) async

    /// The list of phones, or which of them are connected, changed.
    func phonesChanged() async
    /// Listening ended by itself. Start again to go on.
    func stopped(_ error: PhoneLinkError) async
}

public extension PhoneLinkHostDelegate {
    func phonesChanged() async {}
    func stopped(_ error: PhoneLinkError) async {}
}

/// The Mac's side: listens, pairs, checks who connects and passes requests to the delegate.
public actor PhoneLinkHost {
    public struct Configuration: Sendable {
        /// Stays the same for this Mac for good.
        public var mac: UUID
        /// Shown on the phone and, while listening, to everyone on the network.
        public var name: String
        public var confirmationSeconds = PhoneLink.confirmationSeconds
        /// For tests: no Bonjour, and only this Mac can connect.
        var loopbackOnly = false
        var greetingSeconds = PhoneLink.greetingSeconds
        public init(mac: UUID, name: String) { self.mac = mac; self.name = name }
    }

    private struct Code { let expires: Date; var used = false }
    private struct WaitingApproval { let phone: PairedPhone.ID, project: String, job: Int, description: JobDescription, expires: Date }
    private final class Session {
        let phone: PairedPhone
        let channel: Channel
        var events = [PhoneLinkEvent]()
        var isSendingEvents = false
        var isOpen = true
        init(_ phone: PairedPhone, _ channel: Channel) { self.phone = phone; self.channel = channel }
    }

    private let identity: HostIdentity
    private let configuration: Configuration
    private let list: SavedList<PairedPhone>
    private let delegate: any PhoneLinkHostDelegate
    private let now: @Sendable () -> Date
    private let queue = DispatchQueue(label: "gametools.phone-link.host")
    private var listener: NWListener?
    private var codes = [String: Code]()                  // by the SHA-256 of the token
    private var approvals = [Data: WaitingApproval]()     // by nonce
    private var guests = [ObjectIdentifier: Channel]()
    private var sessions = [Session]()                    // the oldest first

    public init(identity: HostIdentity, configuration: Configuration, store: any PhoneLinkStore, delegate: any PhoneLinkHostDelegate) {
        self.init(identity: identity, configuration: configuration, store: store, delegate: delegate, now: { Date() })
    }

    init(identity: HostIdentity, configuration: Configuration, store: any PhoneLinkStore, delegate: any PhoneLinkHostDelegate,
         now: @escaping @Sendable () -> Date) {
        self.identity = identity
        self.configuration = configuration
        list = SavedList(store: store, item: "paired-phones")
        self.delegate = delegate
        self.now = now
    }

    // MARK: Listening

    /// Starts listening and returns the port.
    @discardableResult public func start() async throws -> UInt16 {
        guard listener == nil else { throw PhoneLinkError(.failed, "The Mac is already listening.") }
        let parameters = try LinkTLS.server(identity)
        if configuration.loopbackOnly { parameters.requiredInterfaceType = .loopback } else { parameters.acceptLocalOnly = true }
        let listener: NWListener
        do { listener = try NWListener(using: parameters) } catch { throw Self.cannotListen }
        if !configuration.loopbackOnly {
            var record = NWTXTRecord()
            record["version"] = String(PhoneLink.version)
            record["mac"] = configuration.mac.uuidString
            listener.service = NWListener.Service(name: configuration.name, type: PhoneLink.serviceType, txtRecord: record)
        }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            Task {
                guard let self else { connection.cancel(); return }
                await self.serve(connection)
            }
        }
        let race = Race<UInt16>()
        do {
            return try await withCheckedThrowingContinuation { continuation in
                race.begin(continuation)
                listener.stateUpdateHandler = { [weak self, weak listener] state in
                    switch state {
                    case .ready: race.finish(.success(listener?.port?.rawValue ?? 0))
                    case .failed:
                        if !race.finish(.failure(Self.cannotListen)) { Task { await self?.listenerFailed() } }
                    case .cancelled: race.finish(.failure(PhoneLinkError(.cancelled, "Listening was stopped.")))
                    default: break
                    }
                }
                listener.start(queue: queue)
            }
        } catch {
            listener.cancel()
            if self.listener === listener { self.listener = nil }
            throw error
        }
    }

    private static let cannotListen = PhoneLinkError(.failed, "The Mac can't listen for phones on this network.")

    private func listenerFailed() async {
        guard listener != nil else { return }
        stop()
        await delegate.stopped(Self.cannotListen)
    }

    /// Stops listening, closes every connection, and forgets pairing codes and unanswered approvals. The paired phones stay.
    public func stop() {
        listener?.cancel()
        listener = nil
        codes = [:]
        approvals = [:]
        for guest in guests.values { guest.close() }
        guests = [:]
        for session in sessions { end(session) }
    }

    // MARK: Phones

    /// A new code for one phone, good for five minutes.
    public func newPairingCode() -> PairingCode {
        let token = PhoneLink.random32(), now = now()
        // Old ones stay for an hour, so that a late phone hears "expired" and not "unknown".
        codes = codes.filter { $0.value.expires.addingTimeInterval(3600) > now }
        codes[PhoneLink.sha256(token)] = Code(expires: now.addingTimeInterval(PhoneLink.pairingSeconds))
        return PairingCode(certificate: identity.certificate, token: token, mac: configuration.mac, name: configuration.name)
    }

    /// Makes every code shown so far useless, for when the window with the QR code closes.
    public func cancelPairingCodes() { codes = [:] }

    public func phones() throws -> [PairedPhone] { try list.all() }

    public func connectedPhones() -> Set<PairedPhone.ID> { Set(sessions.map(\.phone.id)) }

    /// Removes the phone and closes its connections at once. If this throws, the phone is still in the list.
    public func remove(_ phone: PairedPhone.ID) async throws {
        approvals = approvals.filter { $0.value.phone != phone }
        let removed = Result { try list.remove(phone) }
        for session in sessions where session.phone.id == phone { end(session, telling: Self.notPaired) }
        try removed.get()
        await delegate.phonesChanged()
    }

    private static let notPaired = PhoneLinkError(.notPaired, "This Mac does not know this phone, or removed it. Pair again with a new code.")

    /// Sends news to every connected phone.
    public func send(_ event: PhoneLinkEvent) {
        for session in sessions {
            if let index = session.events.firstIndex(where: event.replaces) { session.events[index] = event } else { session.events.append(event) }
            // A phone that reads nothing starts afresh when it connects again.
            guard session.events.count <= PhoneLink.waitingEventLimit else { end(session); continue }
            if !session.isSendingEvents {
                session.isSendingEvents = true
                Task { await sendEvents(to: session) }
            }
        }
    }

    private func sendEvents(to session: Session) async {
        while session.isOpen, !session.events.isEmpty {
            let event = session.events.removeFirst()
            do { try await session.channel.send(HostMessage.event(event)) } catch { end(session) }
        }
        session.isSendingEvents = false
    }

    private func end(_ session: Session, telling reason: PhoneLinkError? = nil) {
        guard session.isOpen else { return }
        session.isOpen = false
        sessions.removeAll { $0 === session }
        let channel = session.channel
        guard let reason else { channel.close(); return }
        Task {
            // The phone closes when it has read the reason. If it doesn't, the Mac does.
            try? await channel.deadline(2, reason) { try await channel.send(HostMessage.refused(reason)) }
            try? await Task.sleep(for: .seconds(1))
            channel.close()
        }
    }

    // MARK: One connection

    private func serve(_ connection: NWConnection) async {
        guard listener != nil, guests.count < PhoneLink.guestLimit else { connection.cancel(); return }
        let channel = Channel(connection, queue: queue), key = ObjectIdentifier(channel)
        guests[key] = channel
        let session: Session
        do {
            let phone = try await greet(channel)
            guests[key] = nil
            session = try admit(phone, channel)
        } catch {
            // The place stays taken until the connection is really gone.
            if (try? await channel.send(HostMessage.refused(.shareable(error)))) != nil { await channel.drain(seconds: 5) }
            channel.close()
            guests[key] = nil
            return
        }
        await delegate.phonesChanged()
        do {
            try await channel.send(HostMessage.welcome)
            while session.isOpen {
                guard case .ask(let request) = try await channel.receive(PhoneMessage.self, limit: PhoneLink.requestLimit) else { throw Wire.notUnderstood }
                guard session.isOpen else { break }
                try await answer(request, session)
            }
        } catch {
            if session.isOpen, (error as? PhoneLinkError)?.kind != .closed {
                if (try? await channel.send(HostMessage.refused(.shareable(error)))) != nil { await channel.drain(seconds: 5) }
            }
            end(session)
        }
        await delegate.phonesChanged()
    }

    /// Finds out who is there. Throws unless it is a paired phone, or one that has just been paired.
    private func greet(_ channel: Channel) async throws -> PairedPhone {
        try await channel.open(seconds: configuration.greetingSeconds)
        let mac = configuration.mac.uuidString, challenge = PhoneLink.random32()
        try await channel.send(HostMessage.hello(Hello(mac: mac, challenge: challenge)))
        let late = PhoneLinkError(.timedOut, "The phone did not say who it is in time.")
        let message = try await channel.deadline(configuration.greetingSeconds, late) {
            try await channel.receive(PhoneMessage.self, limit: PhoneLink.greetingLimit)
        }
        switch message {
        case .connect(let message):
            guard message.version == PhoneLink.version else { throw Wire.wrongVersion }
            guard let phone = try list.all().first(where: { $0.id == message.phone }) else { throw Self.notPaired }
            let statement = Statement.connect(certificate: identity.certificate, mac: mac, challenge: challenge, phone: phone.id)
            guard Statement.isSigned(statement, by: phone.connectionKey, message.signature) else { throw Self.notProven }
            return phone
        case .pair(let message):
            guard message.version == PhoneLink.version else { throw Wire.wrongVersion }
            return try await pair(message, challenge: challenge, on: channel)
        case .ask: throw Wire.notUnderstood
        }
    }

    private static let notProven = PhoneLinkError(.signature, "The phone could not prove who it is.")

    private func pair(_ message: PairMessage, challenge: Data, on channel: Channel) async throws -> PairedPhone {
        // The code is used up here, before anyone is asked, so one code can never bring up two questions.
        let token = Data(base64Encoded: message.token) ?? Data(), key = PhoneLink.sha256(token)
        guard let code = codes[key] else { throw PhoneLinkError(.pairingCode, "This Mac does not know the pairing code. Show a new one on the Mac.") }
        guard !code.used else { throw PhoneLinkError(.pairingCode, "The pairing code has already been used. Show a new one on the Mac.") }
        guard code.expires > now() else { throw PhoneLinkError(.pairingCode, "The pairing code has expired. Show a new one on the Mac.") }
        codes[key]?.used = true

        let statement = Statement.pair(certificate: identity.certificate, mac: configuration.mac.uuidString, challenge: challenge, token: message.token,
                                       name: message.name, connectionKey: message.connectionKey, approvalKey: message.approvalKey)
        guard message.connectionKey != message.approvalKey, Statement.isKey(message.approvalKey),
              Statement.isSigned(statement, by: message.connectionKey, message.signature) else { throw Self.notProven }
        let phone = PairedPhone(name: PhoneLink.shown(message.name, or: "iPhone"), connectionKey: message.connectionKey,
                                approvalKey: message.approvalKey, pairedAt: now())
        let late = PhoneLinkError(.timedOut, "Nobody answered on the Mac in time."), delegate = delegate
        guard try await channel.deadline(configuration.confirmationSeconds, late, closes: false, { await delegate.confirmPairing(name: phone.name, id: phone.id) }) else {
            throw PhoneLinkError(.declined, "Pairing was declined on the Mac.")
        }
        // The link may have been stopped while the person was deciding.
        guard guests[ObjectIdentifier(channel)] != nil, listener != nil else { throw Channel.closed }
        try list.save(phone)
        return phone
    }

    private func admit(_ phone: PairedPhone, _ channel: Channel) throws -> Session {
        guard listener != nil else { throw Channel.closed }
        // A phone that lost its connection comes back before the Mac has noticed. Its oldest connection makes room.
        while let oldest = sessions.first(where: { $0.phone.id == phone.id }),
              sessions.count(where: { $0.phone.id == phone.id }) >= PhoneLink.connectionsPerPhone { end(oldest) }
        guard sessions.count < PhoneLink.connectionLimit else { throw PhoneLinkError(.busy, "Too many phones are connected to this Mac.") }
        let session = Session(phone, channel)
        sessions.append(session)
        return session
    }

    // MARK: Requests

    /// An error of the delegate goes to the phone, and the connection stays. An error of the connection ends it.
    private func answer(_ request: PhoneRequest, _ session: Session) async throws {
        if case .capture(let offer) = request { return try await receive(offer, session) }
        let reply: HostReply
        do {
            switch request {
            case .project: reply = .project(try await delegate.project())
            case .jobs(let project): reply = .jobs(try await delegate.jobs(inProject: project))
            case .cancelJob(let project, let job): try await delegate.cancelJob(job, inProject: project); reply = .done
            case .declineJob(let project, let job): try await delegate.declineJob(job, inProject: project); reply = .done
            case .approval(let project, let job): reply = .approval(try await question(project, job, session))
            case .approveJob(let approval): try await approve(approval, session); reply = .done
            case .picture(let project, let asset):
                let picture = try await delegate.picture(ofAsset: asset, inProject: project)
                return try await stream(Outgoing(picture.data, name: "picture.\(picture.format.rawValue)"), session)
            case .file(let project, let asset):
                let file = try Outgoing(try await delegate.file(ofAsset: asset, inProject: project), missing: "The file of this asset can't be read.")
                guard file.bytes <= PhoneLink.fileLimit else { throw PhoneLinkError(.tooLarge, "\(file.name) is larger than 1 GiB.") }
                return try await stream(file, session)
            case .capture: return
            }
        } catch let error as StreamBroken { throw error.reason } catch { return try await session.channel.send(HostMessage.reply(.failed(.shareable(error)))) }
        do { try await session.channel.send(HostMessage.reply(reply)) } catch let error as PhoneLinkError where error.kind == .tooLarge {
            try await session.channel.send(HostMessage.reply(.failed(PhoneLinkError(.tooLarge, "This is too large to show on the phone."))))
        }
    }

    /// The connection failed, not the request.
    private struct StreamBroken: Error { let reason: any Error }

    private func stream(_ outgoing: sending Outgoing, _ session: Session) async throws {
        do { try await Self.send(outgoing, on: session.channel) } catch { throw StreamBroken(reason: error) }
    }

    private nonisolated static func send(_ outgoing: sending Outgoing, on channel: Channel) async throws {
        try await channel.send(HostMessage.reply(.stream(name: outgoing.name, bytes: outgoing.bytes)))
        let slow = PhoneLinkError(.timedOut, "\(outgoing.name) took too long to send."), finish = ContinuousClock.now + .seconds(PhoneLink.fileSeconds(outgoing.bytes))
        while true {
            let piece: Data?
            do { piece = try outgoing.next() } catch { return try await channel.send(HostMessage.reply(.failed(.shareable(error)))) }
            guard let piece else { break }
            try await channel.deadline((finish - .now) / .seconds(1), slow) { try await channel.send(.piece(piece)) }
        }
        try await channel.send(HostMessage.reply(.finished(sha256: outgoing.sha256)))
    }

    // MARK: Approval

    private func question(_ project: String, _ job: Int, _ session: Session) async throws -> ApprovalRequest {
        let description = try await delegate.describeJob(job, inProject: project), phone = session.phone.id
        guard session.isOpen else { throw Channel.closed }
        let mine = approvals.filter { $0.value.phone == phone }.sorted { $0.value.expires < $1.value.expires }
        for old in mine.dropLast(PhoneLink.waitingApprovalsPerPhone - 1) { approvals[old.key] = nil }
        let nonce = PhoneLink.random32()
        approvals[nonce] = WaitingApproval(phone: phone, project: project, job: job, description: description,
                                           expires: now().addingTimeInterval(PhoneLink.approvalSeconds))
        return ApprovalRequest(project: project, job: job, description: description, nonce: nonce, secondsLeft: PhoneLink.approvalSeconds)
    }

    /// The only way to `approveJob`. The signature is checked against what the Mac wrote down when it asked, not against what the phone says now.
    private func approve(_ approval: SignedApproval, _ session: Session) async throws {
        guard let asked = approvals[approval.nonce], asked.phone == session.phone.id else {
            throw PhoneLinkError(.signature, "This approval was already used, or the Mac did not ask for it. Open the job again.")
        }
        approvals[approval.nonce] = nil   // good for one try, right or wrong
        guard asked.expires > now() else { throw PhoneLinkError(.timedOut, "The approval came too late. Open the job again.") }
        let statement = Statement.approve(certificate: identity.certificate, mac: configuration.mac.uuidString, phone: asked.phone, project: asked.project,
                                          job: asked.job, request: asked.description.digest, nonce: approval.nonce)
        guard approval.project == asked.project, approval.job == asked.job,
              Statement.isSigned(statement, by: session.phone.approvalKey, approval.signature) else {
            throw PhoneLinkError(.signature, "The approval is not signed for this job, so nothing was approved.")
        }
        guard try await delegate.describeJob(asked.job, inProject: asked.project) == asked.description else {
            throw PhoneLinkError(.failed, "The job changed in the meantime, so nothing was approved. Open it again.")
        }
        guard session.isOpen else { throw Self.notPaired }   // removed while the Mac was looking
        try await delegate.approveJob(asked.job, inProject: asked.project, as: asked.description, by: session.phone)
    }

    // MARK: Captures

    private func receive(_ offer: CaptureOffer, _ session: Session) async throws {
        let channel = session.channel, phone = session.phone
        let destination: URL
        do {
            try offer.validate()
            destination = try await delegate.destination(for: offer, from: phone)
            guard !FileManager.default.fileExists(atPath: destination.path) else { throw PhoneLinkError(.alreadyThere, "This capture is already on the Mac.") }
        } catch { return try await channel.send(HostMessage.reply(.failed(.shareable(error)))) }
        do { try await Self.collect(offer, at: destination, from: channel) } catch {
            // Files may still be coming, so this connection can't be used for anything else.
            if session.isOpen, (try? await channel.send(HostMessage.reply(.failed(.shareable(error))))) != nil { await channel.drain(seconds: 5) }
            throw Channel.closed
        }
        await delegate.received(offer, at: destination, from: phone)
        try await channel.send(HostMessage.reply(.done))
    }

    private nonisolated static func collect(_ offer: CaptureOffer, at destination: URL, from channel: Channel) async throws {
        try await Files.place(at: destination) { folder in
            let fm = FileManager.default
            try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            #if os(macOS)
            let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
            if let free, free < offer.totalBytes + 1 << 30 { throw PhoneLinkError(.storage, "The Mac does not have enough free space for this capture.") }
            #endif
            try await channel.send(HostMessage.reply(.ready))
            for file in offer.files {
                let url = folder.appending(path: file.path, directoryHint: .notDirectory)
                do { try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true) }
                catch { throw PhoneLinkError(.storage, "\(file.path) could not be written.") }
                let slow = PhoneLinkError(.timedOut, "\(file.path) did not arrive in time.")
                let hash = try await channel.deadline(PhoneLink.fileSeconds(file.bytes), slow) {
                    try await Files.write(url, bytes: file.bytes) { try await channel.receivePiece() }
                }
                guard hash == file.sha256 else { throw PhoneLinkError(.damaged, "\(file.path) did not arrive as it was listed, so the capture was not kept.") }
            }
        }
    }
}
