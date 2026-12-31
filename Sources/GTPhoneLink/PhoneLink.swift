import CryptoKit
import Foundation

/// The local link between the Game Tools app on a Mac and its iPhone app. docs/PHONE_LINK.md describes the protocol.
public enum PhoneLink {
    public static let version = 1
    public static let serviceType = "_gametools._tcp"

    /// Bytes in one message before the phone is known, in one request, and in one answer of the Mac.
    static let greetingLimit = 16 << 10
    static let requestLimit = 1 << 20
    static let answerLimit = 8 << 20
    /// Bytes in one piece of a file.
    static let pieceLimit = 1 << 20

    public static let pictureLimit = 8 << 20
    public static let fileLimit: Int64 = 1 << 30
    public static let captureLimit: Int64 = 1 << 30
    public static let captureFileLimit = 256

    /// Connections that haven't shown who they are yet, connections of known phones, and connections of one phone.
    static let guestLimit = 4
    static let connectionLimit = 8
    static let connectionsPerPhone = 2
    static let waitingApprovalsPerPhone = 16
    static let waitingEventLimit = 256

    static let greetingSeconds = 15.0
    static let answerSeconds = 60.0
    public static let confirmationSeconds = 120.0
    public static let pairingSeconds = 300.0
    public static let approvalSeconds = 120.0

    /// Seconds allowed for a file of `bytes`: a minute, plus a second for every 2 MiB.
    static func fileSeconds(_ bytes: Int64) -> Double { 60 + Double(bytes) / Double(2 << 20) }

    static func random32() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    static func hex(_ bytes: some Sequence<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    static func sha256(_ data: Data) -> String { hex(SHA256.hash(data: data)) }

    static func isHash(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// A plain relative path. No part is empty or starts with a dot, so `..` and hidden files are out too.
    static func isSafe(path: String) -> Bool {
        guard !path.isEmpty, path.utf8.count <= 255, !path.contains("\\"), isPlain(path) else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
    }

    static func isSafe(name: String) -> Bool { isSafe(path: name) && !name.contains("/") }

    /// No control characters.
    static func isPlain(_ text: String) -> Bool { !text.unicodeScalars.contains { $0.properties.generalCategory == .control } }

    /// A name from the other side, fit to show in a sentence.
    static func shown(_ name: String, or fallback: String) -> String {
        let hidden: [Unicode.GeneralCategory] = [.control, .format, .lineSeparator, .paragraphSeparator]
        let kept = String(String.UnicodeScalarView(name.unicodeScalars.filter { !hidden.contains($0.properties.generalCategory) }))
        let short = String(kept.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        return short.isEmpty ? fallback : short
    }
}

/// What went wrong, as a sentence for a person and a kind for the app.
public struct PhoneLinkError: Error, LocalizedError, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// The Mac doesn't know this phone, or removed it. Pair again.
        case notPaired
        /// The pairing code can't be used.
        case pairingCode
        case declined
        case certificate
        case signature
        case version
        case busy
        case tooLarge
        case unsafePath
        /// A file didn't arrive as it was listed.
        case damaged
        case alreadyThere
        case timedOut
        case closed
        case cancelled
        /// The other side sent something this version doesn't understand.
        case message
        case keys
        case storage
        /// The Mac couldn't do what was asked.
        case failed
    }
    public let kind: Kind
    public let message: String
    public init(_ kind: Kind, _ message: String) { self.kind = kind; self.message = message }
    public var errorDescription: String? { message }

    /// Any error as one that may go to the other side. An error that has no sentence of its own could name a folder, so it stays here.
    static func shareable(_ error: any Error) -> PhoneLinkError {
        if let error = error as? PhoneLinkError { return error }
        if error is CancellationError { return PhoneLinkError(.cancelled, "This was cancelled.") }
        if let text = (error as? any LocalizedError)?.errorDescription { return PhoneLinkError(.failed, String(text.prefix(1000))) }
        return PhoneLinkError(.failed, "The Mac could not do this.")
    }
}

/// The bytes that get signed: a label, then each part after its length, so that no two different lists of parts give the same bytes.
struct Statement {
    private(set) var bytes = Data()
    init(_ label: String) { add("gametools-phone-link/1/" + label) }

    mutating func add(_ part: Data) {
        withUnsafeBytes(of: UInt32(part.count).bigEndian) { bytes.append(contentsOf: $0) }
        bytes.append(part)
    }
    mutating func add(_ part: String) { add(Data(part.utf8)) }

    static func connect(certificate: String, mac: String, challenge: Data, phone: String) -> Data {
        var made = Statement("connect")
        made.add(certificate); made.add(mac); made.add(challenge); made.add(phone)
        return made.bytes
    }

    static func pair(certificate: String, mac: String, challenge: Data, token: String, name: String, connectionKey: Data, approvalKey: Data) -> Data {
        var made = Statement("pair")
        made.add(certificate); made.add(mac); made.add(challenge); made.add(token); made.add(name); made.add(connectionKey); made.add(approvalKey)
        return made.bytes
    }

    static func approve(certificate: String, mac: String, phone: String, project: String, job: Int, request: Data, nonce: Data) -> Data {
        var made = Statement("approve-job")
        made.add(certificate); made.add(mac); made.add(phone); made.add(project); made.add(String(job)); made.add(request); made.add(nonce)
        return made.bytes
    }

    static func isKey(_ data: Data) -> Bool { (try? P256.Signing.PublicKey(x963Representation: data)) != nil }

    static func isSigned(_ statement: Data, by key: Data, _ signature: Data) -> Bool {
        guard let key = try? P256.Signing.PublicKey(x963Representation: key),
              let signature = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
        return key.isValidSignature(signature, for: statement)
    }
}
