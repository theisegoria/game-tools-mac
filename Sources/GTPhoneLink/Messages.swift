import Foundation

/// The JSON messages. The first thing on every connection is `hello` from the Mac.
enum HostMessage: Codable, Sendable {
    case hello(Hello)
    /// The phone is known. Requests may follow.
    case welcome
    /// The connection ends with this.
    case refused(PhoneLinkError)
    case reply(HostReply)
    case event(PhoneLinkEvent)
}

struct Hello: Codable, Sendable {
    var version = PhoneLink.version
    let mac: String
    /// 32 random bytes, new for every connection.
    let challenge: Data
}

enum PhoneMessage: Codable, Sendable {
    case pair(PairMessage)
    case connect(ConnectMessage)
    case ask(PhoneRequest)
}

struct PairMessage: Codable, Sendable {
    var version = PhoneLink.version
    let token: String
    let name: String
    let connectionKey: Data
    let approvalKey: Data
    let signature: Data
}

struct ConnectMessage: Codable, Sendable {
    var version = PhoneLink.version
    let phone: String
    let signature: Data
}

enum PhoneRequest: Codable, Sendable {
    case project
    case picture(project: String, asset: String)
    case file(project: String, asset: String)
    case jobs(project: String)
    case cancelJob(project: String, job: Int)
    case declineJob(project: String, job: Int)
    case approval(project: String, job: Int)
    case approveJob(SignedApproval)
    case capture(CaptureOffer)
}

struct SignedApproval: Codable, Sendable {
    let project: String
    let job: Int
    let nonce: Data
    let signature: Data
}

enum HostReply: Codable, Sendable {
    case project(ProjectSummary)
    case jobs([JobSummary])
    case approval(ApprovalRequest)
    case done
    /// Pieces of `bytes` in all follow, then `finished`, or `failed` at any point.
    case stream(name: String, bytes: Int64)
    case finished(sha256: String)
    /// The Mac waits for the files of the capture.
    case ready
    case failed(PhoneLinkError)
}

enum Wire {
    static let wrongVersion = PhoneLinkError(.version, "The iPhone app and Game Tools on the Mac are from different versions. Update both.")
    static let notUnderstood = PhoneLinkError(.message, "The other side sent something this version does not understand.")

    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw notUnderstood }
    }
}
