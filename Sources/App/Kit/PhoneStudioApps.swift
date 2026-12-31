import Foundation
import GTCore
import Observation
import SwiftUI
import TerrainStudioCompanionLink

/// The iPhone apps that came with four of the studios. Each takes only a Mac that says it is its own studio.
enum StudioPhoneApp: String, CaseIterable, Identifiable {
    case groundScan, lightReference, faceCapture, motionCapture
    var id: String { rawValue }
    /// The apps' own names, the same in every language.
    var name: String {
        switch self {
        case .groundScan: "Ground Scan"
        case .lightReference: "Light Reference"
        case .faceCapture: "Face Capture"
        case .motionCapture: "Motion Capture"
        }
    }
    /// The studio's name in the pairing code and on the network.
    var studio: String {
        switch self {
        case .groundScan: "terrain-studio"
        case .lightReference: "neural-light"
        case .faceCapture: "face-animation"
        case .motionCapture: "neural-motion"
        }
    }
    var fileExtension: String { rawValue.lowercased() }
    var format: String { "io.github.theisegoria." + fileExtension }
}

/// Receives from one of those apps while its sheet is open. Every transfer needs a new code and a yes, as in the studios.
@MainActor @Observable final class StudioReceiver {
    struct Place: Sendable {
        var folder: URL
        var secrets: any LinkSecretStore
        /// Tests listen on this Mac only.
        var adjust: @Sendable (inout LinkHost.Configuration) -> Void = { _ in }
        static let standard = Place(folder: .applicationSupportDirectory.appending(path: "GameTools/PhoneLink/StudioApps", directoryHint: .isDirectory),
                                    secrets: KeychainSecretStore(service: "io.github.theisegoria.gametools.studio-apps"))
    }
    struct Asking: Identifiable { let id = UUID(); let files: Int; let bytes: Int64 }

    private(set) var picture: CGImage?
    private(set) var expires: Date?
    private(set) var asking: Asking?
    private(set) var problem: String?
    private(set) var received: String?
    /// For tests.
    @ObservationIgnored private(set) var port: UInt16 = 0
    @ObservationIgnored private(set) var code: PairingCode?

    @ObservationIgnored private let phones: PhoneHost
    @ObservationIgnored private let place: Place
    @ObservationIgnored private var link: LinkHost?
    @ObservationIgnored private var round = UUID()
    @ObservationIgnored private var answer: CheckedContinuation<Bool, Never>?

    init(phones: PhoneHost, place: Place = .standard) { self.phones = phones; self.place = place }

    /// Listens for this app, and for no other. Ends what was before.
    func start(_ app: StudioPhoneApp) async {
        stop()
        received = nil
        let mine = round, place = place
        guard phones.front != nil else { problem = String(localized: "Open a project first. The capture goes into the project whose window was in front last."); return }
        do {
            // A folder for this round only: what is in it later was never imported.
            let inbox = place.folder.appending(path: "Inbox-\(mine.uuidString)", directoryHint: .isDirectory)
            let identity = try await Task.detached(priority: .userInitiated) {
                try LinkIdentity.loadOrCreate(folder: place.folder, secrets: place.secrets, commonName: "Game Tools")
            }.value
            guard mine == round else { return }
            var configuration = LinkHost.Configuration(instance: try instance(), studio: app.studio, name: Host.current().localizedName,
                                                       accepts: [app.format: app.fileExtension], inbox: inbox)
            place.adjust(&configuration)
            let link = LinkHost(identity: identity.identity, leafSHA256: identity.leafSHA256, configuration: configuration) { [weak self] offer in
                await self?.ask(offer, mine) ?? false
            }
            link.onBundle { [weak self] url, _ in Task { @MainActor in await self?.arrived(url, app) } }
            let port = try await link.start()
            guard mine == round else { link.stop(); return }
            self.link = link
            self.port = port
            newCode()
        } catch { if mine == round { problem = ProjectSession.words(error) } }
    }

    func stop() {
        round = UUID()
        link?.stop()
        link = nil
        port = 0
        code = nil; picture = nil; expires = nil; problem = nil
        if let asking { decide(asking.id, false) }
    }

    func newCode() {
        guard let link else { return }
        link.revokePairingCodes()
        let made = link.newPairingCode()
        code = made
        picture = (try? made.encoded()).flatMap(QRPicture.make)
        expires = made.expiration
        problem = picture == nil ? String(localized: "The pairing code could not be drawn.") : nil
    }

    /// Stays the same, so the apps find the Mac again.
    private func instance() throws -> UUID {
        if let saved = try place.secrets.read("instance"), let id = UUID(uuidString: String(decoding: saved, as: UTF8.self)) { return id }
        let id = UUID()
        try place.secrets.write(Data(id.uuidString.utf8), account: "instance")
        return id
    }

    private func ask(_ offer: LinkOffer, _ mine: UUID) async -> Bool {
        guard mine == round, asking == nil, offer.kind == .bundle else { return false }
        let question = Asking(files: offer.files.count, bytes: offer.totalBytes)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(returning: false) }
                answer = continuation
                asking = question
            }
        } onCancel: { Task { @MainActor in self.decide(question.id, false) } }
    }

    func decide(_ id: Asking.ID, _ yes: Bool) {
        guard asking?.id == id else { return }
        asking = nil
        // The code is used up, whatever the answer was.
        code = nil; picture = nil; expires = nil
        answer?.resume(returning: yes)
        answer = nil
    }

    /// The transfer is complete and its hashes are right. The import reads the capture with the studio's own checks.
    private func arrived(_ url: URL, _ app: StudioPhoneApp) async {
        let inbox = url.deletingLastPathComponent()
        do {
            guard let session = phones.front, let importer = PhoneHost.importer(for: app.fileExtension, in: session.environment.registry) else {
                throw CommandError("project.none", String(localized: "No project is open, so the capture was not imported. It is kept in \(inbox.path(percentEncoded: false))."))
            }
            let arrival = try phones.arrival(named: app.name, for: importer, in: session)
            try FileManager.default.moveItem(at: url, to: arrival.item)
            // Only when it is empty.
            rmdir(inbox.path(percentEncoded: false))
            guard await phones.take(arrival, from: app.name)?.value == true else {
                problem = String(localized: "The capture arrived, but the project could not import it. The project's window says why.")
                return
            }
            received = arrival.item.deletingPathExtension().lastPathComponent
        } catch { problem = ProjectSession.words(error) }
    }
}

struct StudioReceiveSheet: View {
    @State var receiver: StudioReceiver
    @State private var app = StudioPhoneApp.groundScan
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text("Receive from a Studio App").font(.title2.bold())
            Picker("App on the iPhone", selection: $app) {
                ForEach(StudioPhoneApp.allCases) { Text(verbatim: $0.name).tag($0) }
            }
            .fixedSize().disabled(receiver.asking != nil)
            if let asking = receiver.asking {
                PhoneQuestion(title: Text("Accept a capture from \(app.name)?"),
                              detail: Text("Files: \(asking.files), \(asking.bytes.formatted(.byteCount(style: .file)))"),
                              yes: "Accept Capture") { receiver.decide(asking.id, $0) }
            } else if let picture = receiver.picture, let expires = receiver.expires {
                PairingPicture(picture: picture, expires: expires) { receiver.newCode() }
                Text("In \(app.name), choose Macs, scan this code, then send the capture. Each transfer needs a new code. Stay on the same network and keep this sheet open.")
                    .foregroundStyle(.secondary)
            } else if let name = receiver.received {
                Label("\(name) is in the project.", systemImage: "checkmark.circle").font(.headline).frame(minHeight: 120)
            } else if receiver.problem == nil {
                ProgressView("Getting ready…").frame(minHeight: 120)
            }
            if let problem = receiver.problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if receiver.asking == nil, receiver.picture == nil, receiver.received != nil || receiver.problem != nil {
                    Button("New Code") { Task { await receiver.start(app) } }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(receiver.asking == nil ? .cancelAction : nil)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(20).frame(width: 420)
        .task(id: app) { await receiver.start(app) }
        .onDisappear { receiver.stop() }
    }
}
