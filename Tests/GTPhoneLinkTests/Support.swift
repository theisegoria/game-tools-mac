import CryptoKit
import Foundation
import Network
import Synchronization
import Testing
@testable import GTPhoneLink

/// Two Macs for the whole run, because making a certificate takes a moment.
enum Certificates {
    static let first = Result { try make() }
    static let second = Result { try make() }

    private static func make() throws -> HostIdentity {
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = MemoryPhoneLinkStore()
        let made = try HostIdentity.loadOrCreate(folder: folder, store: store)
        let again = try HostIdentity.loadOrCreate(folder: folder, store: store)   // what a restarted app does
        #expect(made.certificate == again.certificate)
        return again
    }
}

func scratch() -> URL { FileManager.default.temporaryDirectory.appending(path: "gt-phone-link-\(UUID().uuidString)", directoryHint: .isDirectory) }

/// Keys in memory, in the place of the Secure Enclave.
struct SoftwareKeys: PhoneKeys {
    let connection = P256.Signing.PrivateKey()
    let approval = P256.Signing.PrivateKey()
    var connectionKey: Data { connection.publicKey.x963Representation }
    var approvalKey: Data { approval.publicKey.x963Representation }
    func signConnection(_ statement: Data) throws -> Data { try connection.signature(for: statement).rawRepresentation }
    func signApproval(_ statement: Data, reason: String) async throws -> Data { try approval.signature(for: statement).rawRepresentation }
}

final class Clock: Sendable {
    private let offset = Mutex(0.0)
    func advance(_ seconds: Double) { offset.withLock { $0 += seconds } }
    var now: Date { Date().addingTimeInterval(offset.withLock { $0 }) }
}

/// The Mac app, as far as the link can tell.
final class FakeMac: PhoneLinkHostDelegate {
    struct State {
        var answer = true
        var answerDelay = 0.0
        var asked = [String]()
        var approved = [Int]()
        var declined = [Int]()
        var canceled = [Int]()
        var received = [URL]()
        var request = "scale 2"
    }
    let state = Mutex(State())
    let folder = scratch()
    var inbox: URL { folder.appending(path: "Inbox") }
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 7, count: 2_500_000)

    init() throws { try FileManager.default.createDirectory(at: folder.appending(path: "Inbox"), withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: folder) }

    func confirmPairing(name: String, id: PairedPhone.ID) async -> Bool {
        let (answer, delay) = state.withLock { $0.asked.append(name); return ($0.answer, $0.answerDelay) }
        if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
        return answer
    }
    func project() async throws -> ProjectSummary {
        ProjectSummary(id: "p1", name: "Meadow", assets: [AssetSummary(id: "a1", name: "Wall", kind: "material", tool: "material", state: "ready")])
    }
    func picture(ofAsset asset: String, inProject project: String) async throws -> AssetPicture {
        guard asset == "a1" else { throw PhoneLinkError(.failed, "This asset has no picture.") }
        return try AssetPicture(data: Self.png)
    }
    func file(ofAsset asset: String, inProject project: String) async throws -> URL { folder.appending(path: asset) }
    func jobs(inProject project: String) async throws -> [JobSummary] { [job(7), job(8)] }
    func job(_ id: Int, progress: Double = 0) -> JobSummary {
        JobSummary(id: id, title: "Train", tool: "motion", state: "waitingForApproval", needsApproval: true, progress: progress, message: "")
    }
    func cancelJob(_ job: Int, inProject project: String) async throws { state.withLock { $0.canceled.append(job) } }
    func declineJob(_ job: Int, inProject project: String) async throws { state.withLock { $0.declined.append(job) } }
    /// The same text for every job and project, so that only the ids tell two approvals apart.
    func describeJob(_ job: Int, inProject project: String) async throws -> JobDescription {
        let request = state.withLock { $0.request }
        return JobDescription(title: "Train", lines: [.init(name: "Steps", value: "1000")], requestSHA256: PhoneLink.sha256(Data(request.utf8)))
    }
    func approveJob(_ job: Int, inProject project: String, as description: JobDescription, by phone: PairedPhone) async throws {
        state.withLock { $0.approved.append(job) }
    }
    func destination(for capture: CaptureOffer, from phone: PairedPhone) async throws -> URL { inbox.appending(path: capture.id.uuidString) }
    func received(_ capture: CaptureOffer, at folder: URL, from phone: PairedPhone) async { state.withLock { $0.received.append(folder) } }

    var approved: [Int] { state.withLock { $0.approved } }
    var inboxContents: [String] { (try? FileManager.default.contentsOfDirectory(atPath: inbox.path)) ?? ["unreadable"] }
}

/// A Mac and a phone on the loopback interface. Nothing is advertised.
final class Rig {
    let app: FakeMac
    let host: PhoneLinkHost
    let endpoint: NWEndpoint
    let keys: SoftwareKeys
    let clock: Clock
    let macs: PairedMacs
    let hostStore: MemoryPhoneLinkStore
    let id: UUID
    var client: PhoneLinkClient { PhoneLinkClient(keys: keys, macs: macs, name: "Test Phone") }

    init(certificate: Result<HostIdentity, any Error> = Certificates.first, id: UUID = UUID(), keys: SoftwareKeys = SoftwareKeys(),
         hostStore: MemoryPhoneLinkStore = MemoryPhoneLinkStore(), phoneStore: MemoryPhoneLinkStore = MemoryPhoneLinkStore(),
         confirmationSeconds: Double = 20) async throws {
        app = try FakeMac()
        self.id = id; self.keys = keys; self.hostStore = hostStore
        macs = PairedMacs(store: phoneStore)
        var configuration = PhoneLinkHost.Configuration(mac: id, name: "Test Mac")
        configuration.loopbackOnly = true
        configuration.confirmationSeconds = confirmationSeconds
        let clock = Clock()
        self.clock = clock
        host = PhoneLinkHost(identity: try certificate.get(), configuration: configuration, store: hostStore, delegate: app, now: { clock.now })
        endpoint = .hostPort(host: "127.0.0.1", port: try #require(NWEndpoint.Port(rawValue: try await host.start())))
    }
    deinit { Task { [host] in await host.stop() } }

    func pair() async throws -> MacConnection { try await client.pair(with: await host.newPairingCode(), at: endpoint) }

    /// A TLS connection that has read the greeting and can say anything.
    func raw() async throws -> (Channel, Hello) {
        let certificate = await host.newPairingCode().certificate
        let channel = try await PhoneLinkClient.open(certificate: certificate, at: endpoint)
        guard case .hello(let hello) = try await channel.receive(HostMessage.self, limit: PhoneLink.greetingLimit) else { throw Wire.notUnderstood }
        return (channel, hello)
    }

    func connectMessage(_ hello: Hello, certificate: String) throws -> PhoneMessage {
        let phone = PairedPhone.id(of: keys.connectionKey)
        let statement = Statement.connect(certificate: certificate, mac: hello.mac, challenge: hello.challenge, phone: phone)
        return .connect(ConnectMessage(phone: phone, signature: try keys.signConnection(statement)))
    }

    /// A raw connection of a paired phone, after the welcome.
    func rawPaired() async throws -> Channel {
        let (channel, hello) = try await raw()
        try await channel.send(try connectMessage(hello, certificate: await host.newPairingCode().certificate))
        guard case .welcome = try await channel.receive(HostMessage.self, limit: PhoneLink.greetingLimit) else { throw Wire.notUnderstood }
        return channel
    }
}

extension Channel {
    /// Sends a message and returns the reason of the refusal that comes back.
    func refusal(of message: PhoneMessage) async throws -> PhoneLinkError.Kind? {
        try await send(message)
        switch try await receive(HostMessage.self, limit: PhoneLink.answerLimit) {
        case .refused(let error), .reply(.failed(let error)): return error.kind
        default: return nil
        }
    }
}

/// The kind of the error `work` throws, or nil when it works.
func kind(_ work: () async throws -> Void) async -> PhoneLinkError.Kind? {
    do { try await work(); return nil } catch { return (error as? PhoneLinkError)?.kind ?? .failed }
}

func eventually(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<300 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}
