import Darwin
import Foundation

/// Small wrappers over the system calls that saving depends on.
enum Disk {
    struct Item: Equatable {
        let device: Int32, inode: UInt64, size: Int64, modified: Int64, changed: Int64
        let isFile: Bool, isFolder: Bool, isLink: Bool
    }

    /// Never follows a link at the end of the path. nil means nothing is there.
    static func item(_ path: String) throws -> Item? {
        var s = stat()
        guard lstat(path, &s) == 0 else {
            if errno == ENOENT || errno == ENOTDIR { return nil }
            throw failure("read", path)
        }
        return item(s)
    }

    static func item(_ s: stat) -> Item {
        let type = s.st_mode & S_IFMT
        func ns(_ t: timespec) -> Int64 { Int64(t.tv_sec) &* 1_000_000_000 &+ Int64(t.tv_nsec) }
        return Item(device: s.st_dev, inode: s.st_ino, size: s.st_size, modified: ns(s.st_mtimespec), changed: ns(s.st_ctimespec),
                    isFile: type == S_IFREG, isFolder: type == S_IFDIR, isLink: type == S_IFLNK)
    }

    static func failure(_ verb: String, _ path: String, _ code: Int32 = errno) -> CommandError {
        let name = (path as NSString).lastPathComponent
        if code == ENOSPC || code == EDQUOT {
            return CommandError("disk.full", "Could not \(verb) \(name): the disk is full.", next: "Free some space and try again.")
        }
        return CommandError("disk.failed", "Could not \(verb) \(name): \(String(cString: strerror(code))).")
    }

    static func open(_ path: String, _ flags: Int32, _ mode: mode_t = 0o644) throws -> Int32 {
        while true {
            let fd = Darwin.open(path, flags | O_CLOEXEC, mode)
            if fd >= 0 { return fd }
            if errno != EINTR { throw failure("open", path) }
        }
    }

    static func write(_ data: Data, to fd: Int32, path: String) throws {
        try data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if n > 0 { offset += n } else if n < 0 && errno != EINTR { throw failure("write", path) }
            }
        }
    }

    static func read(_ path: String) throws -> Data {
        let fd = try open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK)
        defer { close(fd) }
        var s = stat()
        guard fstat(fd, &s) == 0 else { throw failure("read", path) }
        guard item(s).isFile else { throw CommandError("disk.failed", "\((path as NSString).lastPathComponent) is not a file.") }
        var out = Data()
        var chunk = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n > 0 { out.append(contentsOf: chunk[0..<n]) } else if n == 0 { return out } else if errno != EINTR { throw failure("read", path) }
        }
    }

    /// `full` also asks the drive to empty its own cache, so everything synced before it is safe too.
    static func sync(_ fd: Int32, path: String, full: Bool = false) throws {
        if full && fcntl(fd, F_FULLFSYNC) == 0 { return }
        // Some volumes don't know F_FULLFSYNC. Plain fsync is the best they have.
        while fsync(fd) != 0 { if errno != EINTR { throw failure("save", path) } }
    }

    static func sync(_ path: String, full: Bool = false) throws {
        let fd = try open(path, O_RDONLY | O_NOFOLLOW_ANY)
        defer { close(fd) }
        try sync(fd, path: path, full: full)
    }

    /// Syncs a file, or everything in a folder.
    static func syncTree(_ path: String) throws {
        if try item(path)?.isFolder == true {
            for name in try names(in: path) { try syncTree(path + "/" + name) }
        }
        try sync(path)
    }

    static func names(in folder: String) throws -> [String] {
        do { return try FileManager.default.contentsOfDirectory(atPath: folder) } catch {
            throw CommandError("disk.failed", "Could not list \((folder as NSString).lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// Replaces a file in one step. `temporary` must be on the same volume.
    static func replaceFile(_ path: String, with data: Data, temporary: String, full: Bool) throws {
        let fd = try open(temporary, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW_ANY)
        do {
            defer { close(fd) }
            try write(data, to: fd, path: path)
            try sync(fd, path: path, full: full)
        }
        guard renamex_np(temporary, path, UInt32(RENAME_NOFOLLOW_ANY)) == 0 else { throw failure("save", path) }
        try sync((path as NSString).deletingLastPathComponent, full: full)
    }

    /// Never replaces, never passes through a link. Returns EEXIST instead of throwing it.
    static func moveNew(_ from: String, _ to: String) throws -> Bool {
        if renamex_np(from, to, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0 { return true }
        if errno == EEXIST { return false }
        throw failure("move", from)
    }

    /// Two files or folders change places in one step, so neither place is ever empty. Never passes through a link.
    /// false on a volume that can't do that, such as Mac OS Extended.
    static func swap(_ one: String, _ other: String) throws -> Bool {
        if renamex_np(one, other, UInt32(RENAME_SWAP | RENAME_NOFOLLOW_ANY)) == 0 { return true }
        if errno == ENOTSUP { return false }
        throw failure("move", one)
    }

    /// What can be said of a file or folder without reading it. Writing to any file in it changes this, moving it does not.
    struct Stamp: Codable, Hashable {
        var files = 0, bytes: Int64 = 0
        /// The dates of all files, added up.
        var dates: Int64 = 0
    }

    /// Links are not followed, and Finder's .DS_Store doesn't count. nil when nothing is there.
    static func stamp(_ path: String) -> Stamp? {
        var paths: [UnsafeMutablePointer<CChar>?] = [strdup(path), nil]
        defer { free(paths[0]) }
        guard (try? item(path)) != .some(nil), let tree = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return nil }
        defer { fts_close(tree) }
        var stamp = Stamp()
        while let entry = fts_read(tree) {
            guard [FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT].contains(Int32(entry.pointee.fts_info)), let s = entry.pointee.fts_statp,
                  !(entry.pointee.fts_namelen == 9 && strcmp(entry.pointee.fts_accpath + strlen(entry.pointee.fts_accpath) - 9, ".DS_Store") == 0) else { continue }
            let item = item(s.pointee)
            stamp.files += 1; stamp.bytes += item.size; stamp.dates &+= item.modified
        }
        return stamp
    }

    static func makeFolder(_ path: String) throws {
        if mkdir(path, 0o755) == 0 { return }
        let code = errno
        guard code == EEXIST, try item(path)?.isFolder == true else {
            if code == EEXIST { throw CommandError("project.unsafePath", "\((path as NSString).lastPathComponent) must be a real folder, not a link or a file.") }
            throw failure("create", path, code)
        }
    }
}

/// An exclusive lock on a file. The system lets go of it when the process ends, however it ends.
final class FolderLock: Sendable {
    private let fd: Int32
    init(_ path: String) throws {
        while true {
            let fd = try Disk.open(path, O_RDWR | O_CREAT | O_NOFOLLOW_ANY)
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                let code = errno
                close(fd)
                if code == EINTR { continue }
                if code == EWOULDBLOCK {
                    throw CommandError("project.locked", "Another program has this project open.", next: "Close it there, or send the command to that program.")
                }
                throw Disk.failure("lock", path, code)
            }
            // Someone may have deleted the file between our open and our lock. Then the lock is worth nothing.
            var s = stat()
            if fstat(fd, &s) == 0, let now = try? Disk.item(path), now.inode == s.st_ino, now.device == s.st_dev { self.fd = fd; return }
            close(fd)
        }
    }
    /// Unlocks first. A program being started at this moment, by any thread, holds a copy of the file for an instant, and
    /// closing alone would leave the project locked until that copy is gone. No program is meant to inherit this lock.
    deinit { flock(fd, LOCK_UN); close(fd) }
}
