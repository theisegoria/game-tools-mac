import Foundation
import GTCore
import Testing
@testable import GTApp

/// The real `gametools` that is inside the app, at a terminal and as an MCP server.
@Suite(.serialized) @MainActor struct ProgramTests {
    // MARK: Approving at a terminal

    /// A waiting job that no tool runs, so approving it never starts a training.
    private func waitingJob(_ place: Place) async throws -> Int {
        let store = try await ProjectStore.open(at: place.project)
        let center = JobCenter(projectRoot: store.root, workerExecutable: helper)
        let job = try await center.enqueue(JobRequest(command: "none.train", input: [:], lane: .gpu, caller: .agent, sources: [], timeLimit: 600,
                                                      diskEstimate: 50_000_000, resultName: "Wall", resultKind: "ntex", tool: "texture"))
        await store.close()
        #expect(job.state == .waitingForApproval)
        return job.id
    }
    private func state(_ place: Place, _ id: Int) async throws -> String? {
        let answer = try await launch(helper, ["job", "status", "\(id)", "--project", place.project.path, "--json"])
        return try JSONDecoder().decode(JSONValue.self, from: Data(answer.out.utf8))["result"]?["state"]?.stringValue
    }

    @Test func aPersonApprovesAtATerminal() async throws {
        let place = try await Place(); defer { place.clean() }
        let id = try await waitingJob(place)
        let approve = ["job", "approve", "\(id)", "--project", place.project.path]

        // A pipe is what an agent's shell has.
        let piped = try await launch(helper, approve, input: "\(id)\n")
        #expect(piped.code == 1 && piped.out.contains("Open the project in Game Tools and approve it there."), "\(piped.out)")
        #expect(!piped.out.contains("to go on"))
        #expect(try await state(place, id) == "waitingForApproval")

        let wrong = try await atTerminal(approve, types: "yes\n")
        #expect(wrong.code == 1 && wrong.out.contains("Not approved. Nothing was changed."), "\(wrong.out)")
        #expect(try await state(place, id) == "waitingForApproval")

        let right = try await atTerminal(approve, types: "\(id)\n")
        #expect(right.code == 0, "\(right.out)")
        #expect(right.out.contains("Job \(id): none.train, makes Wall") && right.out.contains("Stops after 10 minutes at most. Needs about 50 MB of disk."), "\(right.out)")
        // It started, and stopped at once because no tool knows it.
        var now = try await state(place, id)
        for _ in 0..<100 where now != "failed" { try await Task.sleep(for: .milliseconds(100)); now = try await state(place, id) }
        #expect(now == "failed")
    }

    @Test func withAWindowOnlyTheWindowAsks() async throws {
        let place = try await Place(); defer { place.clean() }
        let id = try await waitingJob(place)
        let session = try await place.open()
        let answer = try await atTerminal(["job", "approve", "\(id)", "--project", place.project.path], types: nil)
        #expect(answer.code == 1 && !answer.out.contains("to go on"), "\(answer.out)")
        #expect(session.questions.count == 1)
        #expect(try await session.center.job(id).state == .waitingForApproval)
        await session.close()
    }

    // MARK: The same path by hand and through MCP

    @Test func anAgentMakesTheSameAssetsAsAPerson() async throws {
        let person = try await Place(), agent = try await Place(); defer { person.clean(); agent.clean() }
        let picture = try person.picture()
        let steps: [(String, JSONValue)] = [
            ("material.import", ["picture": .string(picture.path)]),
            ("material.derive", ["material": "Brick", "roughness": 0.25]),
            ("haptic.create", ["name": "Steps"]),
            ("haptic.set", ["rules": "Steps", "setting": "gain", "value": "0.5"]),
            ("asset.rename", ["asset": "Steps", "name": "Walk"]),
        ]
        let byHand = try await person.open()
        for (name, input) in steps {
            let answer = await byHand.run(name, input: input)
            #expect(answer.ok, "\(name): \(String(describing: answer.error))")
        }

        // The agent's project is open in a window all the time.
        let window = try await agent.open()
        let server = try MCPProgram(agent.project, allowRead: person.folder)
        defer { server.stop() }
        let hello = try await server.ask("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "test", "version": "1"]])
        #expect(hello["serverInfo"]?["name"] == "gametools")
        try server.tell("notifications/initialized")
        for (name, input) in steps {
            let result = try await server.ask("tools/call", ["name": "run_write", "arguments": ["command": .string(name), "input": input]])
            #expect(result["isError"]?.boolValue != true, "\(name): \(result)")
        }

        let made = await contents(window), expected = await contents(byHand)
        #expect(made == expected && made.count == 2)
        try await until(10, "the window shows them") { Set(window.model.assets.map(\.name)) == ["Brick", "Walk"] }
        let history = await window.store.history()
        #expect(history.count == steps.count && history.allSatisfy { $0.caller == .agent })
        #expect(window.model.undoName?.hasSuffix("(agent)") == true && window.questions.isEmpty)

        // Undo removes one edit of the agent after the other.
        for left in (0..<steps.count).reversed() {
            window.undo()
            var now = await live(window)
            for _ in 0..<500 where now != left { try await Task.sleep(for: .milliseconds(20)); now = await live(window) }
            #expect(now == left)
        }
        try await until(10, "nothing left") { window.model.assets.isEmpty && window.model.undoName == nil }
        #expect(await contents(window).isEmpty)
        #expect(await contents(byHand).count == 2)
        await byHand.close(); await window.close()
    }

    /// Everything that a person sees or a game gets. Only the ids differ from project to project.
    private func contents(_ session: ProjectSession) async -> Set<[String]> {
        Set(await session.store.assets().map { [$0.name, $0.kind, $0.tool, $0.path, $0.sha256, $0.origin?.command ?? ""] })
    }
    /// Steps that are not undone.
    private func live(_ session: ProjectSession) async -> Int { await session.store.history().filter { !$0.isUndone }.count }

    // MARK: Out of date

    @Test func aChangedMaterialMakesItsTextureOutOfDate() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let picture = try place.picture()
        #expect(await session.run("material.import", input: ["picture": .string(picture.path)]).ok)
        let material = try #require(await session.store.assets().first)
        // Stands in for a finished training.
        let staged = try await session.store.stagingFolder().appending(path: "Brick.ntex")
        try Data("texture".utf8).write(to: staged)
        let origin = Origin(command: "texture.train", settings: [:], sources: [AssetSource(asset: material.id, sha256: material.sha256, role: "material")])
        let texture = try await session.store.add(staged: staged, name: "Brick", kind: "ntex", tool: "texture", origin: origin, caller: .hand)
        await session.refreshNow()
        func state() -> AssetState? { session.model.asset(texture.id)?.state }
        #expect(state() == .current)

        #expect(await session.run("material.derive", input: ["material": .string(material.id), "roughness": 0.25]).ok)
        try await until(10, "out of date") { state() == .outOfDate }
        #expect(session.model.asset(material.id)?.state == .current)
        session.undo()
        try await until(10, "current again") { state() == .current }
        await session.close()
    }
}

/// `gametools mcp` on two pipes. One question at a time.
private final class MCPProgram: @unchecked Sendable {
    private let process = Process(), input = Pipe(), output = Pipe()
    init(_ project: URL, allowRead: URL) throws {
        process.executableURL = helper
        process.arguments = ["mcp", "--project", project.path, "--allow-read", allowRead.path]
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
    }
    private func send(_ message: [String: JSONValue]) throws {
        try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(JSONValue.object(message)) + Data("\n".utf8))
    }
    func tell(_ method: String) throws { try send(["jsonrpc": "2.0", "method": .string(method)]) }
    func ask(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        try send(["jsonrpc": "2.0", "id": 1, "method": .string(method), "params": params])
        let line = try await Task.detached { [self] in
            var line = Data()
            while let byte = try output.fileHandleForReading.read(upToCount: 1), byte != Data("\n".utf8) { line += byte }
            return line
        }.value
        let reply = try JSONDecoder().decode(JSONValue.self, from: line)
        return try #require(reply["result"], "\(reply)")
    }
    /// It ends when its input does.
    func stop() { try? input.fileHandleForWriting.close(); process.waitUntilExit() }
}

/// Runs `gametools` at a terminal of its own. It types only after the question is there. nil types nothing.
private nonisolated func atTerminal(_ arguments: [String], types: String?) async throws -> (code: Int32, out: String) {
    try await Task.detached {
        var person: Int32 = 0, program: Int32 = 0
        try #require(openpty(&person, &program, nil, nil, nil) == 0)
        defer { close(person) }
        let process = Process(), end = FileHandle(fileDescriptor: program, closeOnDealloc: false)
        process.executableURL = helper
        process.arguments = arguments
        process.standardInput = end; process.standardOutput = end; process.standardError = end
        do { try process.run() } catch { close(program); throw error }
        close(program)
        var seen = Data(), typed = false
        let limit = Date.now.addingTimeInterval(60)
        while Date.now < limit {
            var p = pollfd(fd: person, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, 100) > 0 else { if process.isRunning { continue } else { break } }
            var chunk = [UInt8](repeating: 0, count: 4096)
            let n = read(person, &chunk, chunk.count)
            guard n > 0 else { break }
            seen += chunk[0..<n]
            if let types, !typed, String(decoding: seen, as: UTF8.self).contains("to go on: ") {
                typed = true
                _ = Data(types.utf8).withUnsafeBytes { write(person, $0.baseAddress, $0.count) }
            }
        }
        if process.isRunning, Date.now >= limit { process.terminate() }
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: seen, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n"))
    }.value
}

private nonisolated func launch(_ tool: URL, _ arguments: [String], input: String) async throws -> (code: Int32, out: String) {
    try await Task.detached {
        let process = Process(), to = Pipe(), from = Pipe()
        process.executableURL = tool
        process.arguments = arguments
        process.standardInput = to; process.standardOutput = from; process.standardError = from
        _ = fcntl(to.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        try? to.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try? to.fileHandleForWriting.close()
        let data = try from.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }.value
}
