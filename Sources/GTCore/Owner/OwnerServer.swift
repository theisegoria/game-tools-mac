import Darwin
import Foundation
import Synchronization

/// Runs in the app while a project is open. The CLI and MCP send commands here. Start it only after taking the project lock.
/// Each connection carries one request and one answer, on a thread of its own, so a slow client holds up nobody else.
public final class OwnerServer: Sendable {
    public typealias Handler = @Sendable (OwnerRequest) async -> CommandAnswer

    private struct State { var stopped = false; var clients = 0 }
    private let state = Mutex(State())
    private let address: OwnerAddress
    private let listener: Int32
    private let lockFile: Int32
    private let wake: (read: Int32, write: Int32)
    private let socketNode: ino_t
    private let handler: Handler
    private let requestTime: Duration
    private let done = DispatchSemaphore(value: 0)
    static let maxClients = 128

    public var socketPath: String { address.socket }

    public convenience init(project: URL, stateFolder: URL? = nil, handler: @escaping Handler) throws {
        try self.init(project: project, stateFolder: stateFolder, requestTime: .seconds(10), handler: handler)
    }

    /// `requestTime`: how long a client may take to send its request, and again to take its answer.
    init(project: URL, stateFolder: URL?, requestTime: Duration, handler: @escaping Handler) throws {
        let address = try OwnerAddress(project: project, stateFolder: stateFolder)
        try address.prepareFolder()

        // The lock proves that no other server uses this name.
        let lockFile = try Self.takeLock(address.lock)
        var listener: Int32 = -1
        do {
            try Self.removeStale(address.socket)
            listener = try SocketIO.make()
            guard SocketIO.withAddress(address.socket, { bind(listener, $0, $1) }) == 0 else { throw SocketIO.failure("The socket could not be named") }
            // Nobody can connect before listen, so the mode is set in time.
            guard chmod(address.socket, 0o600) == 0 else { throw SocketIO.failure("The socket could not be made private") }
            guard listen(listener, 128) == 0 else { throw SocketIO.failure("The socket could not listen") }
            var info = stat()
            guard lstat(address.socket, &info) == 0 else { throw SocketIO.failure("The socket disappeared") }
            var ends: [Int32] = [0, 0]
            guard pipe(&ends) == 0 else { throw SocketIO.failure("A pipe could not be made") }
            ends.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
            wake = (ends[0], ends[1])
            socketNode = info.st_ino
        } catch {
            if listener >= 0 { close(listener) }
            unlink(address.lock)
            close(lockFile)
            throw error
        }
        self.address = address; self.listener = listener; self.lockFile = lockFile
        self.handler = handler; self.requestTime = requestTime
        SocketIO.onThread("owner socket") { [self] in acceptLoop() }
    }

    /// Stops taking requests and removes the socket. Commands that already started still finish and answer.
    public func stop() {
        let first = state.withLock { s in defer { s.stopped = true }; return !s.stopped }
        guard first else { return }
        var byte: UInt8 = 1
        _ = write(wake.write, &byte, 1)
        done.wait()
    }

    private static func takeLock(_ path: String) throws -> Int32 {
        for _ in 0..<20 {
            let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw SocketIO.failure("The socket lock could not be opened") }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); break }
            // A server that was stopping may have removed this file after it was opened here. Then the lock means nothing.
            var held = stat(), named = stat()
            if fstat(fd, &held) == 0, lstat(path, &named) == 0, held.st_ino == named.st_ino { return fd }
            close(fd)
        }
        throw CommandError("owner.busy", "Another process already answers for this project.")
    }

    /// Only a socket of this user that nobody answers is removed. The caller holds the lock.
    private static func removeStale(_ path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid() else {
            throw CommandError("owner.folder", "\(path) is not a socket of this user. It was left alone.")
        }
        let fd = try SocketIO.make()
        defer { close(fd) }
        let connected = SocketIO.withAddress(path) { connect(fd, $0, $1) } == 0
        guard !connected, errno == ECONNREFUSED else {
            throw CommandError("owner.busy", "Another process already answers for this project.")
        }
        guard unlink(path) == 0 else { throw SocketIO.failure("The old socket could not be removed") }
    }

    private func acceptLoop() {
        while true {
            var fds = [pollfd(fd: listener, events: Int16(POLLIN), revents: 0), pollfd(fd: wake.read, events: Int16(POLLIN), revents: 0)]
            if poll(&fds, 2, -1) < 0, errno != EINTR { usleep(50_000); continue }
            if fds[1].revents != 0 { break }
            guard fds[0].revents != 0 else { continue }
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else {
                // Out of file descriptors, for example. Wait instead of spinning.
                if errno != EAGAIN, errno != EINTR, errno != ECONNABORTED { usleep(50_000) }
                continue
            }
            SocketIO.prepare(fd)
            guard SocketIO.isSameUser(fd) else { close(fd); continue }
            let room = state.withLock { s in
                guard s.clients < Self.maxClients else { return false }
                s.clients += 1
                return true
            }
            guard room else { close(fd); continue }
            SocketIO.onThread("owner client") { [self] in
                serve(fd)
                close(fd)
                state.withLock { $0.clients -= 1 }
            }
        }
        // Remove the socket only if it is still ours. The lock file goes while it is still locked.
        var info = stat()
        if lstat(address.socket, &info) == 0, info.st_ino == socketNode { unlink(address.socket) }
        unlink(address.lock)
        close(listener); close(wake.read); close(wake.write); close(lockFile)
        done.signal()
    }

    private func serve(_ fd: Int32) {
        var command = ""
        let answer: CommandAnswer
        do {
            var request = try WireJSON.decode(OwnerRequest.self, from: SocketIO.readFrame(fd, until: .now + requestTime))
            // `hand` means a real person in the app. Nothing that arrives here can be that.
            if request.caller == .hand { request.caller = .agent }
            command = request.command
            answer = run(request)
        } catch let error as CommandError {
            answer = CommandAnswer(command: command, error: error)
        } catch {
            answer = CommandAnswer(command: command, error: CommandError("owner.badMessage", "The request is not valid."))
        }
        do {
            try SocketIO.write(fd, Self.encode(answer, command: command), until: .now + requestTime)
        } catch {}   // The client left. The command has already run, and the project log shows it.
    }

    private static func encode(_ answer: CommandAnswer, command: String) throws -> Data {
        do { return try SocketIO.frame(JSONEncoder().encode(answer)) } catch {
            let problem = CommandError("owner.badAnswer", "The command finished, but its answer could not be sent.",
                                       next: "Look at the project before trying again.")
            return try SocketIO.frame(JSONEncoder().encode(CommandAnswer(command: command, error: problem)))
        }
    }

    private func run(_ request: OwnerRequest) -> CommandAnswer {
        let slot = AnswerSlot()
        Task { [handler] in slot.set(await handler(request)) }
        return slot.wait()
    }
}

/// Carries an answer from a task to a waiting thread.
private final class AnswerSlot: Sendable {
    private let value = Mutex<CommandAnswer?>(nil)
    private let ready = DispatchSemaphore(value: 0)
    func set(_ answer: CommandAnswer) { value.withLock { $0 = answer }; ready.signal() }
    func wait() -> CommandAnswer { ready.wait(); return value.withLock { $0! } }
}
