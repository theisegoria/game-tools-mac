import Foundation
import Synchronization
import Testing
@testable import GTCore

private struct Place: ~Copyable {
    let base: URL, project: URL, state: URL
    init(depth: Int = 0) throws {
        base = URL(filePath: "/private/tmp/gt-owner-\(UUID().uuidString.prefix(8))")
        var folder = base
        for _ in 0..<depth { folder.append(path: String(repeating: "long folder ", count: 10)) }
        project = folder.appending(path: "Project")
        state = depth > 0 ? folder.appending(path: "State") : base.appending(path: "State")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: base) }
    func server(requestTime: Duration = .seconds(10), _ handler: @escaping OwnerServer.Handler = echo) throws -> OwnerServer {
        try OwnerServer(project: project, stateFolder: state, requestTime: requestTime, handler: handler)
    }
    func client() throws -> OwnerClient { try OwnerClient(project: project, stateFolder: state) }
}
@Sendable private func echo(_ r: OwnerRequest) async -> CommandAnswer {
    CommandAnswer(command: r.command, output: CommandOutput(["input": r.input, "caller": .string(r.caller.rawValue), "dryRun": .bool(r.dryRun)]))
}
private func mode(_ path: String) -> mode_t { var info = stat(); return lstat(path, &info) == 0 ? info.st_mode & 0o777 : 0 }
private func rawConnect(_ path: String) throws -> Int32 {
    let fd = try SocketIO.make()
    #expect(SocketIO.withAddress(path) { connect(fd, $0, $1) } == 0)
    return fd
}

@Suite(.timeLimit(.minutes(1))) struct OwnerSocketTests {
    @Test func roundTrip() async throws {
        let place = try Place(), client = try place.client()
        #expect(try await client.send(OwnerRequest(command: "x.y", input: [:], caller: .cli)) == nil)
        let server = try place.server()
        #expect(client.isOwned())
        #expect(mode(server.socketPath) == 0o600)
        #expect(mode((server.socketPath as NSString).deletingLastPathComponent) == 0o700)
        let big = JSONValue.string(String(repeating: "é", count: 1_000_000))
        let answer = try await client.send(OwnerRequest(command: "x.y", input: ["a": 1, "big": big], caller: .cli, dryRun: true))
        #expect(answer?.command == "x.y" && answer?.result == ["input": ["a": 1, "big": big], "caller": "cli", "dryRun": true])
        server.stop(); server.stop()
        #expect(!FileManager.default.fileExists(atPath: server.socketPath))
        #expect(try await client.send(OwnerRequest(command: "x.y", input: [:], caller: .cli)) == nil)
    }

    @Test func handIsNeverBelieved() async throws {
        let place = try Place(), server = try place.server()
        defer { server.stop() }
        for (sent, seen) in [(Caller.hand, "agent"), (.agent, "agent"), (.cli, "cli")] {
            let answer = try await place.client().send(OwnerRequest(command: "x.y", input: ["caller": "hand"], caller: sent))
            #expect(answer?.result["caller"]?.stringValue == seen)
        }
    }

    @Test func slowClientsBlockNobody() async throws {
        let place = try Place(), server = try place.server(requestTime: .milliseconds(700))
        defer { server.stop() }
        var silent: [Int32] = []
        for _ in 0..<20 {
            let fd = try rawConnect(server.socketPath)
            _ = write(fd, [0, 0, 1] as [UInt8], 3)
            silent.append(fd)
        }
        let client = try place.client(), start = ContinuousClock.now
        try await withThrowingTaskGroup(of: Int?.self) { group in
            for i in 0..<60 { group.addTask { try await client.send(OwnerRequest(command: "x.y", input: .int(i), caller: .agent))?.result["input"]?.intValue } }
            var seen = Set<Int>()
            for try await i in group { if let i { seen.insert(i) } }
            #expect(seen.count == 60)
        }
        #expect(.now - start < .seconds(10))      // one after the other would take 14
        // Each silent client is told and then let go.
        for fd in silent {
            let answer = try JSONDecoder().decode(CommandAnswer.self, from: SocketIO.readFrame(fd, until: .now + .seconds(5)))
            #expect(answer.error?.code == "owner.timeout")
            close(fd)
        }
    }

    @Test func badFramesAreRefused() async throws {
        let place = try Place(), server = try place.server()
        defer { server.stop() }
        let deep = Data(String(repeating: "[", count: 100_000).utf8)
        for (bytes, code) in [(Data([0xFF, 0xFF, 0xFF, 0xFF]), "owner.tooLarge"), (Data([0, 0, 0, 0]), "owner.tooLarge"),
                              (try SocketIO.frame(Data("{}".utf8)), "owner.badMessage"), (try SocketIO.frame(deep), "owner.badMessage")] {
            let fd = try rawConnect(server.socketPath)
            try SocketIO.write(fd, bytes, until: .now + .seconds(5))
            let answer = try JSONDecoder().decode(CommandAnswer.self, from: SocketIO.readFrame(fd, until: .now + .seconds(5)))
            #expect(answer.error?.code == code)
            close(fd)
        }
        #expect(try await place.client().send(OwnerRequest(command: "x.y", input: [:], caller: .cli))?.ok == true)
    }

    @Test func clientMayLeaveEarly() async throws {
        let place = try Place(), ran = Mutex(0)
        let server = try place.server { r in
            try? await Task.sleep(for: .milliseconds(200))
            ran.withLock { $0 += 1 }
            return CommandAnswer(command: r.command, output: CommandOutput(.string(String(repeating: "x", count: 3_000_000))))
        }
        defer { server.stop() }
        let fd = try rawConnect(server.socketPath)
        try SocketIO.write(fd, SocketIO.frame(JSONEncoder().encode(OwnerRequest(command: "x.y", input: [:], caller: .cli))), until: .now + .seconds(5))
        close(fd)
        await #expect(throws: CommandError.self) {
            _ = try await place.client().send(OwnerRequest(command: "x.y", input: [:], caller: .cli), timeout: .milliseconds(50))
        }
        #expect(try await place.client().send(OwnerRequest(command: "x.y", input: [:], caller: .cli))?.ok == true)
        #expect(ran.withLock { $0 } == 3)      // both others still finished
    }

    @Test func staleSocketIsReplacedAndLiveOneIsNot() async throws {
        let place = try Place()
        let address = try OwnerAddress(project: place.project, stateFolder: place.state)
        try address.prepareFolder()
        // A socket file whose process is gone.
        let dead = try SocketIO.make()
        #expect(SocketIO.withAddress(address.socket) { bind(dead, $0, $1) } == 0)
        close(dead)
        #expect(FileManager.default.fileExists(atPath: address.socket))
        #expect(try await place.client().send(OwnerRequest(command: "x.y", input: [:], caller: .cli)) == nil)

        let server = try place.server()
        #expect(throws: CommandError.self) { _ = try place.server() }
        #expect(try await place.client().send(OwnerRequest(command: "x.y", input: [:], caller: .cli))?.ok == true)
        server.stop()

        // Something else that listens there, without the lock.
        let live = try SocketIO.make()
        #expect(SocketIO.withAddress(address.socket) { bind(live, $0, $1) } == 0 && listen(live, 5) == 0)
        #expect(throws: CommandError.self) { _ = try place.server() }
        #expect(FileManager.default.fileExists(atPath: address.socket))
        close(live); unlink(address.socket)

        // A plain file in the way is never deleted.
        try Data("keep".utf8).write(to: URL(filePath: address.socket))
        #expect(throws: CommandError.self) { _ = try place.server() }
        #expect(try String(contentsOfFile: address.socket, encoding: .utf8) == "keep")
    }

    @Test func onlyOneOfManyStartsWins() async throws {
        let place = try Place(), project = place.project, state = place.state
        for _ in 0..<30 {
            let servers = await withTaskGroup(of: OwnerServer?.self) { group in
                for _ in 0..<8 { group.addTask { try? OwnerServer(project: project, stateFolder: state, handler: echo) } }
                return await group.reduce(into: [OwnerServer]()) { if let s = $1 { $0.append(s) } }
            }
            #expect(servers.count == 1)
            #expect(try await place.client().send(OwnerRequest(command: "x.y", input: [:], caller: .cli))?.ok == true)
            servers.forEach { $0.stop() }
        }
    }

    @Test func folderThatIsALinkIsRefused() throws {
        let place = try Place(), elsewhere = place.base.appending(path: "Elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: place.state, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: place.state.appending(path: "run"), withDestinationURL: elsewhere)
        #expect(throws: CommandError.self) { _ = try place.server() }
    }

    @Test func veryLongProjectPath() async throws {
        let place = try Place(depth: 6)
        #expect(place.project.path.utf8.count > 700)
        let server = try place.server()
        #expect(server.socketPath.utf8.count <= OwnerAddress.maxPath)
        #expect(mode((server.socketPath as NSString).deletingLastPathComponent) == 0o700)
        #expect(try await place.client().send(OwnerRequest(command: "x.y", input: [:], caller: .cli))?.ok == true)
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: server.socketPath + ".lock"))
    }

    @Test func everySpellingFindsTheSameSocket() throws {
        let place = try Place(), link = place.base.appending(path: "Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: place.project)
        let names = try [place.project, link, place.base.appending(path: "PROJECT"), place.project.appending(path: "../Project/")]
            .map { try OwnerAddress(project: $0, stateFolder: place.state).socket }
        #expect(Set(names).count == 1)
        #expect(try OwnerAddress(project: place.base, stateFolder: place.state).socket != names[0])
        #expect(throws: CommandError.self) { _ = try OwnerAddress(project: place.base.appending(path: "None"), stateFolder: place.state) }
    }
}
