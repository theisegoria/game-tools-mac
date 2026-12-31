import CryptoKit
import Darwin
import Foundation

extension AssetKind {
    /// For `AssetSource.content`. nil when the whole file counts.
    public func contentHash(of url: URL) throws -> String? { try content.map { FileHash.sha256(try $0(url)) } }
}

public enum FileHash {
    /// Lowercase hex. A folder's hash covers the sorted relative paths and hashes of its files.
    /// Links are never followed, .DS_Store and empty folders don't count.
    public static func sha256(of url: URL) throws -> String {
        var cache = HashCache()
        return try sha256(path: url.path(percentEncoded: false), cache: &cache)
    }

    /// `allowLinks: false` refuses a folder that has a link in it.
    static func sha256(path given: String, cache: inout HashCache, allowLinks: Bool = true) throws -> String {
        let path = given.count > 1 && given.hasSuffix("/") ? String(given.dropLast()) : given
        guard let item = try Disk.item(path) else {
            throw CommandError("file.missing", "\((path as NSString).lastPathComponent) does not exist.")
        }
        if item.isFile { return try file(path, item, &cache) }
        guard item.isFolder else { throw unsupported(path) }
        var lines: [(path: [UInt8], hash: String)] = []
        try collect(path, "", allowLinks, &lines, &cache)
        lines.sort { $0.path.lexicographicallyPrecedes($1.path) }
        var hash = SHA256()
        for line in lines {
            hash.update(data: line.path)
            hash.update(data: Data([0]))
            hash.update(data: Data(line.hash.utf8))
            hash.update(data: Data([0]))
        }
        return hex(hash.finalize())
    }

    static func sha256(_ data: Data) -> String { hex(SHA256.hash(data: data)) }

    /// Relative paths of the files in a folder, sorted.
    static func files(in folder: String) throws -> [String] {
        var out: [String] = []
        func walk(_ prefix: String) throws {
            for name in try Disk.names(in: folder + "/" + prefix) where name != ".DS_Store" {
                if try Disk.item(folder + "/" + prefix + name)?.isFolder == true { try walk(prefix + name + "/") } else { out.append(prefix + name) }
            }
        }
        try walk("")
        return out.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    private static func collect(_ root: String, _ prefix: String, _ allowLinks: Bool, _ lines: inout [(path: [UInt8], hash: String)],
                                _ cache: inout HashCache) throws {
        for name in try Disk.names(in: prefix.isEmpty ? root : root + "/" + prefix) where name != ".DS_Store" {
            let relative = prefix + name, path = root + "/" + relative
            guard let item = try Disk.item(path) else { throw CommandError("file.changing", "\(name) disappeared while it was being read.", next: "Try again.") }
            // Different volumes store é in different ways. One form keeps the hash the same on all of them.
            let key = Array(relative.precomposedStringWithCanonicalMapping.utf8)
            if item.isFolder { try collect(root, relative + "/", allowLinks, &lines, &cache) }
            else if item.isFile { lines.append((key, try file(path, item, &cache))) }
            else if item.isLink && allowLinks {
                let target = try FileManager.default.destinationOfSymbolicLink(atPath: path)
                lines.append((key, "link:" + target))
            } else { throw unsupported(path) }
        }
    }

    private static func file(_ path: String, _ item: Disk.Item, _ cache: inout HashCache) throws -> String {
        if let known = cache.hash(of: item) { return known }
        let fd = try Disk.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        defer { close(fd) }
        var before = stat(), after = stat()
        guard fstat(fd, &before) == 0 else { throw Disk.failure("read", path) }
        guard Disk.item(before).isFile else { throw unsupported(path) }
        var hash = SHA256()
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 20, alignment: 16)
        defer { buffer.deallocate() }
        while true {
            let n = read(fd, buffer.baseAddress!, buffer.count)
            if n > 0 { hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buffer[0..<n])) }
            else if n == 0 { break }
            else if errno != EINTR { throw Disk.failure("read", path) }
        }
        let result = hex(hash.finalize())
        // Only remember it if nobody wrote to the file while it was read.
        if fstat(fd, &after) == 0, Disk.item(before) == Disk.item(after) { cache.remember(Disk.item(after), result) }
        return result
    }

    private static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    private static func unsupported(_ path: String) -> CommandError {
        CommandError("file.unsupported", "\((path as NSString).lastPathComponent) is a link or a special file.", next: "Use the real file or folder.")
    }
}

/// Hashes of files already read, valid while size, dates and inode stay the same.
struct HashCache {
    private struct Key: Hashable { let device: Int32, inode: UInt64 }
    private var known: [Key: (item: Disk.Item, hash: String)] = [:]
    private(set) var filesRead = 0

    func hash(of item: Disk.Item) -> String? {
        guard let entry = known[Key(device: item.device, inode: item.inode)], entry.item == item else { return nil }
        return entry.hash
    }
    mutating func remember(_ item: Disk.Item, _ hash: String) {
        filesRead += 1
        known[Key(device: item.device, inode: item.inode)] = (item, hash)
    }
    /// Our own renames touch the change date and nothing else. Keep the hash across them.
    mutating func moved(from old: Disk.Item, to new: Disk.Item) {
        guard let hash = hash(of: old), old.inode == new.inode, old.device == new.device, old.size == new.size, old.modified == new.modified else { return }
        known[Key(device: new.device, inode: new.inode)] = (new, hash)
    }
}
