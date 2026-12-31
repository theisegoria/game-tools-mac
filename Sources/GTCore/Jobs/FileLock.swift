import Foundation
import Synchronization

/// An exclusive flock on a small file. The system frees it when its last holder exits, however it exits.
final class FileLock: Sendable {
    private let descriptor: Mutex<Int32>

    private init(_ fd: Int32) { descriptor = Mutex(fd) }
    deinit { release() }

    /// nil when someone else holds it.
    static func attempt(_ url: URL) throws -> FileLock? {
        let fd = try open(url)
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return FileLock(fd) }
        let code = errno
        close(fd)
        if code == EWOULDBLOCK || code == EINTR { return nil }
        throw CommandError("job.lock", "Could not lock \(url.lastPathComponent): \(String(cString: strerror(code))).")
    }

    /// Blocks the thread until the lock is free. Waiters are served in the order they came.
    static func wait(_ url: URL) throws -> FileLock {
        let fd = try open(url)
        while flock(fd, LOCK_EX) != 0 {
            let code = errno
            if code == EINTR { continue }
            close(fd)
            throw CommandError("job.lock", "Could not lock \(url.lastPathComponent): \(String(cString: strerror(code))).")
        }
        return FileLock(fd)
    }

    /// Tries for a moment, because another process may hold the lock just to look at a job.
    static func soon(_ url: URL) async throws -> FileLock? {
        for _ in 0..<50 {
            if let lock = try attempt(url) { return lock }
            try await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }

    /// Takes over a lock that the parent process passed down, if `fd` really is that file.
    static func adopt(_ fd: Int32, _ url: URL) -> FileLock? {
        var mine = stat(), file = stat()
        guard fstat(fd, &mine) == 0, stat(url.path, &file) == 0, mine.st_ino == file.st_ino, mine.st_dev == file.st_dev,
              flock(fd, LOCK_EX | LOCK_NB) == 0 else { return nil }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)   // programs the runner starts must not keep the job alive
        return FileLock(fd)
    }

    var fd: Int32 { descriptor.withLock { $0 } }

    /// Only closes. An explicit unlock would also free the copy a worker inherited.
    func release() {
        descriptor.withLock { if $0 >= 0 { close($0); $0 = -1 } }
    }

    private static func open(_ url: URL) throws -> Int32 {
        let first = Darwin.open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard first >= 0 else {
            throw CommandError("job.lock", "Could not open \(url.lastPathComponent): \(String(cString: strerror(errno))).")
        }
        // Keep clear of 0, 1 and 2, which a new worker replaces.
        let fd = fcntl(first, F_DUPFD_CLOEXEC, 3)
        close(first)
        guard fd >= 0 else { throw CommandError("job.lock", "Too many open files.") }
        return fd
    }
}

/// The Mac-wide places where jobs run: one GPU job, two CPU jobs.
enum LaneLock {
    static func stateDirectory(_ environment: [String: String]) throws -> URL {
        let url = StateFolder.url(environment)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }

    /// Waits for a free place in the order jobs came. nil when `isStopping` turned true first.
    static func acquire(_ lane: Lane, in directory: URL, isStopping: @escaping @Sendable () -> Bool) async throws -> FileLock? {
        let slots = lane == .gpu ? ["gpu.lock"] : ["cpu-1.lock", "cpu-2.lock"]
        guard let turn = try await turn(directory.appending(path: "\(lane.rawValue).turn"), isStopping) else { return nil }
        defer { turn.release() }
        while !isStopping() {
            for slot in slots {
                if let lock = try FileLock.attempt(directory.appending(path: slot)) { return lock }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    private struct Waiting { var abandoned = false; var outcome: Result<FileLock, any Error>? }
    private final class Box: Sendable { let state = Mutex(Waiting()) }

    /// The blocking wait has its own thread, so a cancel is still noticed.
    private static func turn(_ url: URL, _ isStopping: @Sendable () -> Bool) async throws -> FileLock? {
        let box = Box()
        Thread.detachNewThread {
            let outcome = Result { try FileLock.wait(url) }
            box.state.withLock { if !$0.abandoned { $0.outcome = outcome } }   // otherwise it frees itself
        }
        while true {
            if let outcome = box.state.withLock({ $0.outcome }) { return try outcome.get() }
            if isStopping() {
                box.state.withLock { $0.abandoned = true; $0.outcome = nil }
                return nil
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
