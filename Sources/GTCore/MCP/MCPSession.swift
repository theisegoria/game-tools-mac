import Darwin
import Foundation
import Synchronization

/// One connection. Reading, pings and time limits stay off the Swift concurrency threads, so a busy command cannot hold them up.
final class MCPSession: Sendable {
    private let server: MCPServer
    private let input: FileHandle
    private let output: FileHandle
    private let fd: Int32
    private let ownsFD: Bool
    private let writing = Mutex(false)      // true once the output is closed
    private let running = Mutex(0)          // commands still at work, answered or not
    private let open = DispatchGroup()      // calls that have no answer yet
    private let droppable = Mutex<[RequestID: @Sendable () -> Void]>([:])   // calls without an answer that the client may cancel
    private let streams = Mutex<Set<RequestID>>([])                         // open 2026-07-28 streams of notices
    /// A queue of its own. The global queues share a thread limit with Swift concurrency and stall when commands block.
    private let clock = DispatchQueue(label: "mcp time limits", qos: .userInitiated)

    init(_ server: MCPServer, input: FileHandle, output: FileHandle) {
        self.server = server; self.input = input; self.output = output
        var fd = output.fileDescriptor, owns = false
        if fd == STDOUT_FILENO {
            fflush(stdout)
            let copy = fcntl(STDOUT_FILENO, F_DUPFD_CLOEXEC, 3)
            if copy >= 0 { dup2(STDERR_FILENO, STDOUT_FILENO); fd = copy; owns = true }
        }
        self.fd = fd; ownsFD = owns
        // A closed pipe becomes an error here instead of ending the process.
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
    }

    func start(_ finished: @escaping @Sendable () -> Void) {
        SocketIO.onThread("mcp input") { [self] in
            readLines()
            for id in streams.withLock({ $0 }) { send(server.streamEnd(id)) }
            open.notify(queue: clock) { [self] in
                if ownsFD { close(fd) }
                finished()
            }
        }
    }

    private func readLines() {
        let source = input.fileDescriptor
        var buffer = Data(), skipping = false
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while !writing.withLock({ $0 }) {
            var p = pollfd(fd: source, events: Int16(POLLIN), revents: 0)
            let ready = poll(&p, 1, 1000)      // looks up now and then to see whether the output closed
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            let n = Darwin.read(source, &chunk, chunk.count)
            if n < 0, errno == EINTR || errno == EAGAIN { continue }
            guard n > 0 else { break }
            var rest = chunk[0..<n]
            while let end = rest.firstIndex(of: 0x0A) {
                if !skipping { buffer.append(contentsOf: rest[..<end]); take(buffer) }
                skipping = false
                buffer = Data()
                rest = rest[(end + 1)...]
            }
            if !skipping { buffer.append(contentsOf: rest) }
            if buffer.count > server.maxLine {
                buffer = Data(); skipping = true
                send(MCPServer.error(.null, -32600, "The message is longer than \(server.maxLine) bytes"))
            }
        }
        if !buffer.isEmpty { take(buffer) }
    }

    private func take(_ line: Data) {
        guard line.count <= server.maxLine else {
            return send(MCPServer.error(.null, -32600, "The message is longer than \(server.maxLine) bytes"))
        }
        switch server.read(line) {
        case .none: break
        case .now(let reply): send(reply)
        case .work(let work): begin(work)
        case .listen(let id):
            streams.withLock { _ = $0.insert(id) }
            send(MCPServer.streamStart(id))
        case .dropped(let id):
            streams.withLock { _ = $0.remove(id) }
            droppable.withLock { $0[id] }?()
        }
    }

    private func begin(_ work: MCPServer.Work) {
        let room = running.withLock { n in
            guard n < MCPServer.maxRunning else { return false }
            n += 1
            return true
        }
        guard room else { return send(work.refuse(.busy)) }
        open.enter()
        let answered = Once()
        let finish: @Sendable (MCPMessage?) -> Void = { [self] reply in
            guard answered.first() else { return }
            if work.canBeDropped { droppable.withLock { $0[work.id] = nil } }
            if let reply { send(reply) }
            open.leave()
        }
        let limit = DispatchWorkItem { finish(work.refuse(.late)) }
        clock.asyncAfter(deadline: .now() + server.timeout / .seconds(1), execute: limit)
        let start: @Sendable () -> Task<Void, Never> = { [self] in
            Task {
                let reply = await work.run()
                running.withLock { $0 -= 1 }
                finish(reply)
            }
        }
        guard work.canBeDropped else { _ = start(); return }
        // Under the lock, so that a command that ends at once is entered before `finish` takes it out.
        droppable.withLock { calls in
            let task = start()
            calls[work.id] = {
                finish(nil)
                if work.canStop { task.cancel() }
            }
        }
    }

    private func send(_ message: MCPMessage) {
        guard var data = try? message.data() else { return }
        data.append(0x0A)
        writing.withLock { closed in
            guard !closed else { return }
            do { try SocketIO.write(fd, data, until: nil) } catch { closed = true }
        }
    }
}

private final class Once: Sendable {
    private let done = Mutex(false)
    func first() -> Bool { done.withLock { d in defer { d = true }; return !d } }
}
