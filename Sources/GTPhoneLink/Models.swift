import CryptoKit
import Foundation

public struct AssetSummary: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let kind: String
    public let tool: String
    public let state: String
    public init(id: String, name: String, kind: String, tool: String, state: String) {
        self.id = id; self.name = name; self.kind = kind; self.tool = tool; self.state = state
    }
}

/// The project that is open on the Mac.
public struct ProjectSummary: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let assets: [AssetSummary]
    public init(id: String, name: String, assets: [AssetSummary]) { self.id = id; self.name = name; self.assets = assets }
}

/// A PNG or JPEG picture of an asset, at most 8 MiB.
public struct AssetPicture: Hashable, Sendable {
    public enum Format: String, Sendable { case png, jpeg }
    public let data: Data
    public let format: Format

    /// Throws when the data is too large or is no PNG or JPEG.
    public init(data: Data) throws {
        guard data.count <= PhoneLink.pictureLimit else { throw PhoneLinkError(.tooLarge, "The picture is larger than 8 MiB.") }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { format = .png }
        else if data.starts(with: [0xFF, 0xD8, 0xFF]) { format = .jpeg }
        else { throw PhoneLinkError(.message, "The picture is not a PNG or JPEG.") }
        self.data = data
    }
}

public struct JobSummary: Codable, Hashable, Identifiable, Sendable {
    public let id: Int
    public let title: String
    public let tool: String
    /// The state as the Mac names it, such as `running`.
    public let state: String
    public let needsApproval: Bool
    public let progress: Double      // 0...1
    public let message: String
    public init(id: Int, title: String, tool: String, state: String, needsApproval: Bool, progress: Double, message: String) {
        self.id = id; self.title = title; self.tool = tool; self.state = state
        self.needsApproval = needsApproval; self.progress = progress; self.message = message
    }
}

/// What a person reads before approving a job. The signature covers all of it.
public struct JobDescription: Codable, Hashable, Sendable {
    public struct Line: Codable, Hashable, Sendable {
        public let name: String
        public let value: String
        public init(name: String, value: String) { self.name = name; self.value = value }
    }
    public let title: String
    public let lines: [Line]
    /// SHA-256 of the complete request on the Mac, so that a change the lines don't show counts as a change too.
    public let requestSHA256: String
    public init(title: String, lines: [Line], requestSHA256: String) { self.title = title; self.lines = lines; self.requestSHA256 = requestSHA256 }

    /// Both sides work this out from the text they have. It is never sent.
    var digest: Data {
        var made = Statement("job-description")
        made.add(title); made.add(requestSHA256); made.add(String(lines.count))
        for line in lines { made.add(line.name); made.add(line.value) }
        return Data(SHA256.hash(data: made.bytes))
    }
}

/// The Mac's question for one job. It can be answered once, within two minutes, by the phone that asked for it.
public struct ApprovalRequest: Codable, Hashable, Sendable {
    public let project: String
    public let job: Int
    public let description: JobDescription
    public let nonce: Data
    public let secondsLeft: Double
}

public struct CaptureFile: Codable, Hashable, Sendable {
    public let path: String
    public let bytes: Int64
    public let sha256: String
    public init(path: String, bytes: Int64, sha256: String) { self.path = path; self.bytes = bytes; self.sha256 = sha256 }
}

/// A capture the phone wants to send: a folder of files, listed with their sizes and hashes.
public struct CaptureOffer: Codable, Hashable, Identifiable, Sendable {
    public let id: UUID
    /// The kind of capture, such as `face-capture`.
    public let kind: String
    public let name: String
    public let files: [CaptureFile]
    public init(id: UUID, kind: String, name: String, files: [CaptureFile]) { self.id = id; self.kind = kind; self.name = name; self.files = files }

    /// Lists and hashes every file in `folder`.
    public init(id: UUID = UUID(), kind: String, name: String, folder: URL) throws {
        guard let found = FileManager.default.enumerator(atPath: folder.path) else { throw PhoneLinkError(.storage, "The capture could not be read.") }
        var files = [CaptureFile]()
        for case let path as String in found {
            let type = found.fileAttributes?[.type] as? FileAttributeType
            if type == .typeDirectory { continue }
            guard type == .typeRegular else { throw PhoneLinkError(.unsafePath, "The capture holds something that is not a plain file.") }
            guard files.count < PhoneLink.captureFileLimit else { throw CaptureOffer.tooMany }
            let (hash, bytes) = try Files.hash(folder.appending(path: path))
            files.append(CaptureFile(path: path, bytes: bytes, sha256: hash))
        }
        self.init(id: id, kind: kind, name: name, files: files.sorted { $0.path < $1.path })
        try validate()
    }

    public var totalBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

    private static let tooMany = PhoneLinkError(.tooLarge, "The capture has more than \(PhoneLink.captureFileLimit) files.")

    /// Throws unless the list is complete and safe to act on.
    public func validate() throws {
        guard !kind.isEmpty, kind.utf8.count <= 128, PhoneLink.isPlain(kind) else { throw PhoneLinkError(.message, "The capture does not say what it is.") }
        guard name.utf8.count <= 255, PhoneLink.isPlain(name) else { throw PhoneLinkError(.message, "The capture's name can't be used.") }
        guard !files.isEmpty else { throw PhoneLinkError(.message, "The capture has no files.") }
        guard files.count <= PhoneLink.captureFileLimit else { throw CaptureOffer.tooMany }
        var seen = Set<String>(), total: Int64 = 0
        for file in files {
            guard PhoneLink.isSafe(path: file.path) else { throw PhoneLinkError(.unsafePath, "The capture has a file name that is not allowed.") }
            // Disks here usually treat upper and lower case, and both ways to write an accent, as the same name.
            guard seen.insert(file.path.precomposedStringWithCanonicalMapping.lowercased()).inserted else {
                throw PhoneLinkError(.unsafePath, "The capture lists \(file.path) twice.")
            }
            guard file.bytes >= 0 else { throw PhoneLinkError(.message, "\(file.path) has no valid size.") }
            guard file.bytes <= PhoneLink.fileLimit else { throw PhoneLinkError(.tooLarge, "\(file.path) is larger than 1 GiB.") }
            guard PhoneLink.isHash(file.sha256) else { throw PhoneLinkError(.message, "\(file.path) has no valid SHA-256.") }
            total += file.bytes   // at most 256 GiB, so it can't overflow
        }
        guard total <= PhoneLink.captureLimit else { throw PhoneLinkError(.tooLarge, "The capture is larger than 1 GiB.") }
    }
}

/// News from the Mac.
public enum PhoneLinkEvent: Codable, Hashable, Sendable {
    /// Read the project again. The id is empty when no project is open.
    case projectChanged(project: String)
    case jobChanged(project: String, job: JobSummary)

    /// A newer event replaces a waiting one about the same thing.
    func replaces(_ other: PhoneLinkEvent) -> Bool {
        switch (self, other) {
        case (.projectChanged, .projectChanged): true
        case (.jobChanged(let project, let job), .jobChanged(let otherProject, let otherJob)): project == otherProject && job.id == otherJob.id
        default: false
        }
    }
}

/// What the Mac shows as a QR code and the phone scans.
public struct PairingCode: Codable, Equatable, Sendable {
    public let service: String
    public let version: Int
    /// SHA-256 of the Mac's certificate, in lowercase hexadecimal.
    public let certificate: String
    /// 32 random bytes in Base64. Good for one phone, for five minutes.
    public let token: String
    public let mac: UUID
    public let name: String

    init(certificate: String, token: Data, mac: UUID, name: String) {
        service = PhoneLink.serviceType
        version = PhoneLink.version
        self.certificate = certificate
        self.token = token.base64EncodedString()
        self.mac = mac
        self.name = name
    }

    /// The content of the QR code.
    public func encoded() throws -> Data { try Wire.encode(self) }

    public init(scanned data: Data) throws {
        struct Start: Decodable { let service: String; let version: Int }
        guard data.count <= 2048, let start = try? JSONDecoder().decode(Start.self, from: data), start.service == PhoneLink.serviceType else {
            throw PhoneLinkError(.pairingCode, "This is not a Game Tools pairing code.")
        }
        guard start.version == PhoneLink.version else { throw Wire.wrongVersion }
        guard let code = try? JSONDecoder().decode(PairingCode.self, from: data), PhoneLink.isHash(code.certificate),
              Data(base64Encoded: code.token)?.count == 32 else {
            throw PhoneLinkError(.pairingCode, "The pairing code is damaged. Show a new one on the Mac.")
        }
        self = code
    }
}
