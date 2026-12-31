import CryptoKit
import Darwin
import Foundation

/// One command sent to the process that owns the project.
public struct OwnerRequest: Codable, Sendable, Hashable {
    public var command: String
    public var input: JSONValue
    public var caller: Caller
    public var dryRun: Bool
    public init(command: String, input: JSONValue, caller: Caller, dryRun: Bool = false) {
        self.command = command; self.input = input; self.caller = caller; self.dryRun = dryRun
    }
}

/// Decodes JSON from outside. Very deep nesting is refused first, because decoding it could use up the stack.
enum WireJSON {
    static let maxDepth = 64
    static func isTooDeep(_ data: Data) -> Bool {
        var depth = 0, inString = false, escaped = false
        for byte in data {
            if inString {
                if escaped { escaped = false } else if byte == 0x5C { escaped = true } else if byte == 0x22 { inString = false }
                continue
            }
            switch byte {
            case 0x22: inString = true
            case 0x5B, 0x7B: depth += 1; if depth > maxDepth { return true }
            case 0x5D, 0x7D: depth -= 1
            default: break
            }
        }
        return false
    }
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard !isTooDeep(data) else { throw CommandError("owner.badMessage", "The message is nested too deeply.") }
        return try JSONDecoder().decode(type, from: data)
    }
}

/// Where a project's socket lives. The name comes from the project's real path, so every spelling finds the same one.
struct OwnerAddress {
    let folder: String
    let socket: String
    var lock: String { socket + ".lock" }
    /// sun_path holds 104 bytes, one of them for the closing zero.
    static let maxPath = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1

    init(project: URL, stateFolder: URL? = nil) throws {
        guard let real = RealPath.existing(project.path(percentEncoded: false)) else {
            throw CommandError("usage.noProject", "There is no project at \(project.path(percentEncoded: false)).")
        }
        let state = stateFolder ?? Self.defaultStateFolder()
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        guard let realState = RealPath.existing(state.path(percentEncoded: false)) else {
            throw CommandError("owner.folder", "The state folder cannot be opened.")
        }
        var folder = realState + "/run"
        var socket = folder + "/" + Self.shortHash(real) + ".sock"
        if socket.utf8.count > Self.maxPath {
            // The user's own temporary folder is short. The state folder joins the hash so that two of them never meet.
            guard let base = RealPath.existing(Self.userTemporaryFolder()) else {
                throw CommandError("owner.folder", "The user's temporary folder cannot be opened.")
            }
            folder = base + "/gametools-run"
            socket = folder + "/" + Self.shortHash(realState + "\0" + real) + ".sock"
            guard socket.utf8.count <= Self.maxPath else {
                throw CommandError("owner.folder", "No folder is short enough for the socket.")
            }
        }
        self.folder = folder; self.socket = socket
    }

    static func defaultStateFolder() -> URL {
        if let set = ProcessInfo.processInfo.environment["GAMETOOLS_STATE_DIR"], !set.isEmpty { return URL(filePath: set) }
        return URL.applicationSupportDirectory.appending(path: "GameTools")
    }
    /// Asked from the system, not TMPDIR, so that the app and a shell agree.
    static func userTemporaryFolder() -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let n = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        guard n > 0, n <= buffer.count else { return NSTemporaryDirectory() }
        return String(decoding: buffer.prefix(n - 1).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
    static func shortHash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    /// A folder only this user can open.
    func prepareFolder() throws {
        if mkdir(folder, 0o700) != 0, errno != EEXIST { throw SocketIO.failure("The socket folder could not be made") }
        try checkFolder()
        guard chmod(folder, 0o700) == 0 else { throw SocketIO.failure("The socket folder could not be made private") }
    }
    func checkFolder() throws {
        var info = stat()
        guard lstat(folder, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else {
            throw CommandError("owner.folder", "\(folder) is not a folder that belongs to this user.")
        }
    }
}

/// Blocking socket calls with deadlines. Use only on a thread of its own, never on a Swift concurrency thread.
enum SocketIO {
    static let maxFrame = 16 * 1024 * 1024

    static func failure(_ text: String) -> CommandError { CommandError("owner.socket", "\(text): \(String(cString: strerror(errno))).") }

    static func make() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw failure("A socket could not be made") }
        prepare(fd)
        return fd
    }
    /// Not inherited by child processes, never raises SIGPIPE, never blocks without a deadline.
    static func prepare(_ fd: Int32) {
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }
    static func withAddress<R>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> R) -> R {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8.prefix(OwnerAddress.maxPath)) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
    static func isSameUser(_ fd: Int32) -> Bool {
        var uid = uid_t.max, gid = gid_t.max
        return getpeereid(fd, &uid, &gid) == 0 && uid == geteuid()
    }

    /// deadline nil waits as long as the other side stays connected.
    static func wait(_ fd: Int32, _ events: Int32, until deadline: ContinuousClock.Instant?) throws {
        while true {
            var timeout: Int32 = -1
            if let deadline {
                let left = (deadline - .now) / .milliseconds(1)
                guard left > 0 else { throw CommandError("owner.timeout", "The other side took too long.") }
                timeout = Int32(min(left.rounded(.up), 60_000))
            }
            var p = pollfd(fd: fd, events: Int16(events), revents: 0)
            let n = poll(&p, 1, timeout)
            if n > 0 { return }
            if n < 0, errno != EINTR { throw failure("Waiting for the socket failed") }
        }
    }
    static func write(_ fd: Int32, _ data: Data, until deadline: ContinuousClock.Instant?) throws {
        var offset = 0
        while offset < data.count {
            let n = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + offset, $0.count - offset) }
            if n > 0 { offset += n; continue }
            if errno == EAGAIN { try wait(fd, POLLOUT, until: deadline) } else if errno != EINTR { throw failure("Sending failed") }
        }
    }
    static func read(_ fd: Int32, count: Int, until deadline: ContinuousClock.Instant?) throws -> Data {
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: min(count, 65_536))
        while data.count < count {
            let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, min($0.count, count - data.count)) }
            if n > 0 { data.append(contentsOf: chunk[0..<n]); continue }
            if n == 0 { throw CommandError("owner.closed", "The connection closed before the whole message arrived.") }
            if errno == EAGAIN { try wait(fd, POLLIN, until: deadline) } else if errno != EINTR { throw failure("Receiving failed") }
        }
        return data
    }

    /// Four bytes of length, high byte first, then that many bytes of JSON.
    static func frame(_ body: Data) throws -> Data {
        guard body.count <= maxFrame else { throw CommandError("owner.tooLarge", "The message is larger than \(maxFrame) bytes.") }
        return withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) } + body
    }
    static func readFrame(_ fd: Int32, until deadline: ContinuousClock.Instant?) throws -> Data {
        let count = try read(fd, count: 4, until: deadline).reduce(0) { $0 << 8 | Int($1) }
        guard count > 0, count <= maxFrame else { throw CommandError("owner.tooLarge", "The message length \(count) is not allowed.") }
        return try read(fd, count: count, until: deadline)
    }

    /// Runs blocking work on its own thread.
    static func onThread(_ name: String, _ body: @escaping @Sendable () -> Void) {
        let thread = Thread(block: body)
        thread.name = name
        thread.stackSize = 4 * 1024 * 1024
        thread.start()
    }
}
