import CryptoKit
import Foundation

/// Files on their way in and out. A file is always read and written in pieces, never as a whole.
enum Files {
    static func hash(_ url: URL) throws -> (sha256: String, bytes: Int64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256(), bytes: Int64 = 0
        while let piece = try handle.read(upToCount: PhoneLink.pieceLimit), !piece.isEmpty {
            hash.update(data: piece)
            bytes += Int64(piece.count)
        }
        return (PhoneLink.hex(hash.finalize()), bytes)
    }

    /// Writes a new file of exactly `bytes` from the pieces `next` gives, and returns its SHA-256.
    static func write(_ url: URL, bytes: Int64, next: () async throws -> Data) async throws -> String {
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw PhoneLinkError(.storage, "\(url.lastPathComponent) could not be written.")
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var hash = SHA256(), left = bytes
        while left > 0 {
            let piece = try await next()
            guard piece.count <= left else { throw PhoneLinkError(.damaged, "\(url.lastPathComponent) is longer than its listed size.") }
            hash.update(data: piece)
            do { try handle.write(contentsOf: piece) } catch { throw PhoneLinkError(.storage, "\(url.lastPathComponent) could not be written. The disk may be full.") }
            left -= Int64(piece.count)
        }
        return PhoneLink.hex(hash.finalize())
    }

    /// Makes a hidden folder next to `destination`, lets `fill` put the result at the URL it gets, and moves that into place in one rename.
    /// The hidden folder is gone afterwards, whatever happened. Nothing at `destination` is ever replaced.
    static func place(at destination: URL, _ fill: (URL) async throws -> Void) async throws {
        let fm = FileManager.default
        let there = PhoneLinkError(.alreadyThere, "\(destination.lastPathComponent) is already there.")
        guard !fm.fileExists(atPath: destination.path) else { throw there }
        let staging = destination.deletingLastPathComponent().appending(path: ".incoming-\(UUID().uuidString)", directoryHint: .isDirectory)
        do { try fm.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        catch { throw PhoneLinkError(.storage, "The folder for \(destination.lastPathComponent) can't be written.") }
        defer { try? fm.removeItem(at: staging) }
        let work = staging.appending(path: destination.lastPathComponent)
        try await fill(work)
        try Task.checkCancellation()
        guard renamex_np(work.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw errno == EEXIST ? there : PhoneLinkError(.storage, "\(destination.lastPathComponent) could not be moved into place.")
        }
    }
}

/// Something that is sent in pieces: a picture in memory or a file.
final class Outgoing {
    let name: String
    let bytes: Int64
    private let data: Data
    private let handle: FileHandle?
    private var sent: Int64 = 0
    private var hash = SHA256()

    init(_ data: Data, name: String) { self.name = name; self.data = data; bytes = Int64(data.count); handle = nil }

    init(_ file: URL, missing: String) throws {
        let file = file.resolvingSymlinksInPath()
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true, let size = values.fileSize,
              let handle = try? FileHandle(forReadingFrom: file) else { throw PhoneLinkError(.failed, missing) }
        name = file.lastPathComponent
        bytes = Int64(size)
        data = Data()
        self.handle = handle
    }

    deinit { try? handle?.close() }

    /// Nil when everything went out.
    func next() throws -> Data? {
        let left = bytes - sent
        guard left > 0 else { return nil }
        let count = Int(min(left, Int64(PhoneLink.pieceLimit)))
        let piece = handle == nil ? data.dropFirst(Int(sent)).prefix(count) : try handle?.read(upToCount: count) ?? Data()
        guard !piece.isEmpty else { throw PhoneLinkError(.damaged, "\(name) changed while it was sent.") }
        hash.update(data: piece)
        sent += Int64(piece.count)
        return piece
    }

    var sha256: String { PhoneLink.hex(hash.finalize()) }
}
