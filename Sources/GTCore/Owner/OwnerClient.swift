import Darwin
import Foundation

/// Sends commands to the app that has the project open.
public struct OwnerClient: Sendable {
    private let address: OwnerAddress

    public init(project: URL, stateFolder: URL? = nil) throws {
        address = try OwnerAddress(project: project, stateFolder: stateFolder)
    }

    /// nil when nobody is listening, so the caller may take the project lock itself. Throws when the connection broke.
    /// After "owner.closed" or "owner.timeout" the command may still have run.
    /// `timeout` covers the answer too. nil waits until the command is finished.
    public func send(_ request: OwnerRequest, timeout: Duration? = nil) async throws -> CommandAnswer? {
        let body = try SocketIO.frame(JSONEncoder().encode(request))
        let deadline = timeout.map { ContinuousClock.now + $0 }
        return try await withCheckedThrowingContinuation { continuation in
            SocketIO.onThread("owner request") { [address] in
                continuation.resume(with: Result { try Self.exchange(address, body, deadline) })
            }
        }
    }

    /// True when a server answers for this project.
    public func isOwned() -> Bool {
        guard let fd = try? Self.connect(address) else { return false }
        close(fd)
        return true
    }

    private static func exchange(_ address: OwnerAddress, _ body: Data, _ deadline: ContinuousClock.Instant?) throws -> CommandAnswer? {
        guard let fd = try connect(address) else { return nil }
        defer { close(fd) }
        try SocketIO.write(fd, body, until: deadline ?? .now + .seconds(30))
        let data = try SocketIO.readFrame(fd, until: deadline)
        guard let answer = try? WireJSON.decode(CommandAnswer.self, from: data) else {
            throw CommandError("owner.badMessage", "The app sent an answer that could not be read.", next: "Look at the project before trying again.")
        }
        return answer
    }

    private static func connect(_ address: OwnerAddress) throws -> Int32? {
        var info = stat()
        guard lstat(address.socket, &info) == 0 else { return nil }
        try address.checkFolder()
        // A full queue refuses like a dead socket does, so ask a few times.
        for attempt in 0..<5 {
            if attempt > 0 { usleep(20_000) }
            let fd = try SocketIO.make()
            let result = SocketIO.withAddress(address.socket) { Darwin.connect(fd, $0, $1) }
            if result == 0 {
                guard SocketIO.isSameUser(fd) else { close(fd); throw CommandError("owner.stranger", "Another user answers for this project.") }
                return fd
            }
            let code = errno
            close(fd)
            if code == ENOENT { return nil }
            guard code == ECONNREFUSED || code == EAGAIN || code == EINTR else { errno = code; throw SocketIO.failure("The app could not be reached") }
        }
        return nil
    }
}
