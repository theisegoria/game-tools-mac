import Foundation
import Synchronization
import Testing
@testable import GTCore

/// A tool whose job is the dummy that `JobHelper` builds. As a GPU job, it waits for a person when an agent asks for it.
private enum DummyTool: ToolModule {
    static let descriptor = ModuleDescriptor(id: "dummy", name: "Dummy", symbol: "star", accent: 0, toolVersion: "1")
    static let assetKinds = [AssetKind(id: "dummy", fileExtension: "dummy", isFolder: false, inspect: { _ in [:] })]
    static let commands = [Command(name: "dummy.run", summary: "Work", input: Schema([
        Field("seconds", .number, "How long", default: 0), Field("fail", .bool, "Fail", default: false)]), effect: .job(.gpu)) { input, context in
        guard !context.dryRun else { return CommandOutput() }
        let job = try await context.requireJobs().enqueue(dummyRequest(input, caller: context.caller))
        return CommandOutput([:], job: job.id, warnings: ["It takes a while."])
    }]
    static let jobRunners = [JobRunner(command: "dummy.run") { _ in throw CancellationError() }]
}
private enum LongTool: ToolModule {
    static let descriptor = ModuleDescriptor(id: "long", name: "Long", symbol: "star", accent: 0, toolVersion: "1")
    static let assetKinds: [AssetKind] = []
    static let commands = (0..<40).map { Command(name: "long.c\($0)", summary: "Fake", effect: .read) { _, _ in CommandOutput() } }
}
private let tools = CommandRegistry(modules: [ProjectModule.self, DummyTool.self])

/// The Tasks extension of 2026-07-28, over real jobs with a real worker process.
@Suite(.timeLimit(.minutes(5))) struct MCPTasksTests {
    private struct Desk: Sendable {
        let bench: CommandBench, host: CommandHost
        init() async throws {
            bench = try CommandBench()
            await (try ProjectStore.create(at: bench.project)).close()
            host = CommandHost(registry: tools, project: bench.project, workerExecutable: try await JobHelper.built.value)
        }
        func wire() -> Wire {
            Wire(MCPServer(registry: tools, project: bench.project) { [self] name, input in     // self keeps the folder until the server ends
                let (input, dry) = MCPServer.splitDryRun(input)
                return await host.execute(name, input: input, caller: .agent, dryRun: dry)
            })
        }
        /// What a person does in the app.
        func approve(_ job: Int) async {
            let answer = await host.execute("job.approve", input: ["job": .int(job)], caller: .hand)
            #expect(answer.ok, "\(String(describing: answer.error))")
        }
        func state(_ job: Int) async -> String? { await host.execute("job.status", input: ["job": .int(job)], caller: .agent).result["state"]?.stringValue }
        func file(_ job: Int) throws -> String { try MCPTask.folder(job, bench.project).url.appending(path: MCPTask.file).path }
    }
    private func get(_ wire: Wire, _ task: String) async throws -> JSONValue? {
        try await wire.ask("tasks/get", #""taskId":"\#(task)""#, tasks: true)?["result"]
    }
    private func start(_ wire: Wire, _ arguments: String = "{}") async throws -> String {
        let made = try await wire.askTool("dummy_run", arguments, tasks: true)?["result"]
        return try #require(made?["taskId"]?.stringValue)
    }
    private func wait(_ wire: Wire, _ task: String, until test: (JSONValue?) -> Bool = { $0?["status"] != "working" }) async throws -> JSONValue? {
        var state: JSONValue?
        for _ in 0..<600 {
            state = try await get(wire, task)
            if test(state) { return state }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CommandError("test.timeout", "The task is still \(String(describing: state))")
    }

    @Test func aJobIsATaskFromStartToResult() async throws {
        let desk = try await Desk(), wire = desk.wire()
        let reply = try await wire.askTool("dummy_run", tasks: true)
        let made = try #require(reply?["result"])
        #expect(made["resultType"] == "task" && made["status"] == "working" && made["ttlMs"] == .null && made["content"] == nil)
        #expect(try #require(made["pollIntervalMs"]?.intValue) > 0)
        let message = try #require(made["statusMessage"]?.stringValue)
        #expect(message.contains("person's approval") && message.contains("It takes a while."))
        let task = try #require(made["taskId"]?.stringValue)
        #expect(task.hasPrefix("1-") && task.count == 38)
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let created = try style.parse(#require(made["createdAt"]?.stringValue)), updated = try style.parse(#require(made["lastUpdatedAt"]?.stringValue))
        #expect(abs(created.timeIntervalSinceNow) < 60 && updated >= created)

        // Nothing that the agent sends can approve the job, and it is not asked to.
        let waiting = try await get(wire, task)
        #expect(waiting?["resultType"] == "complete" && waiting?["status"] == "working" && waiting?["inputRequests"] == nil && waiting?["result"] == nil)
        let update = try await wire.ask("tasks/update", #""taskId":"\#(task)","inputResponses":{"approval":{"action":"accept","content":{"approve":true}}}"#, tasks: true)
        #expect(update?["result"]?["resultType"] == "complete" && update?["error"] == nil)
        let refused = try await wire.askTool("job_approve", #"{"job":1}"#, tasks: true)?["result"]
        #expect(refused?["structuredContent"]?["error"]?["code"] == "approval.personOnly")
        #expect(await desk.state(1) == "waitingForApproval")

        await desk.approve(1)
        let done = try await wait(wire, task), result = done?["result"]
        #expect(done?["status"] == "completed" && done?["resultType"] == "complete" && done?["createdAt"] == made["createdAt"])
        #expect(result?["resultType"] == "complete" && result?["isError"] == false && result?["content"]?.arrayValue?.count == 1)
        let answer = result?["structuredContent"]
        #expect(answer?["command"] == "dummy.run" && answer?["job"] == 1 && answer?["result"]?["made"]?["name"] == "Brick", "\(String(describing: answer))")
        let file = try #require(answer?["outputs"]?.arrayValue?.first), path = try #require(file["path"]?.stringValue)
        #expect(try file["sha256"]?.stringValue == FileHash.sha256(of: desk.bench.project.appending(path: path)))

        // Too late to cancel. That is still acknowledged.
        #expect(try await wire.ask("tasks/cancel", #""taskId":"\#(task)""#, tasks: true)?["result"]?["resultType"] == "complete")
        await wire.finish()

        // The task outlives the server that made it.
        let next = desk.wire()
        #expect(try await get(next, task)?["status"] == "completed")
        await next.finish()
    }

    @Test func tasksAreCanceled() async throws {
        let desk = try await Desk(), wire = desk.wire()
        func cancel(_ task: String) async throws {
            let reply = try await wire.ask("tasks/cancel", #""taskId":"\#(task)""#, tasks: true)?["result"]
            guard case .object(let fields)? = reply else { Issue.record("no acknowledgement"); return }
            #expect(fields.keys.sorted() == ["_meta", "resultType"] && fields["resultType"] == "complete")
        }
        let waiting = try await start(wire)
        try await cancel(waiting)
        let first = try await get(wire, waiting)
        #expect(first?["status"] == "cancelled" && first?["result"] == nil)
        #expect(await desk.state(1) == "canceled")

        let running = try await start(wire, #"{"seconds":25}"#)
        await desk.approve(2)
        _ = try await wait(wire, running) { $0?["statusMessage"]?.stringValue?.contains("running, 50%") == true }
        try await cancel(running)
        #expect(try await wait(wire, running)?["status"] == "cancelled")
        #expect(await desk.state(2) == "canceled")
        await wire.finish()
    }

    @Test func aFailedJobIsACompletedTaskWithAnError() async throws {
        let desk = try await Desk(), wire = desk.wire()
        let task = try await start(wire, #"{"fail":true}"#)
        await desk.approve(1)
        let end = try await wait(wire, task), answer = end?["result"]?["structuredContent"]
        #expect(end?["status"] == "completed" && end?["error"] == nil && end?["result"]?["isError"] == true)
        #expect(answer?["error"]?["code"] == "dummy.failed" && answer?["command"] == "dummy.run")
        await wire.finish()
    }

    /// Without the extension, and in the old version, a job is a number, and the plain tools follow it.
    @Test func clientsWithoutTasksUseThePlainTools() async throws {
        let desk = try await Desk(), wire = desk.wire()
        func answer(_ reply: JSONValue?) -> JSONValue? { reply?["result"]?["structuredContent"] }
        let new = try await wire.askTool("dummy_run"), old = try await wire.call("dummy_run")
        #expect(new?["result"]?["resultType"] == "complete" && answer(new)?["job"] == 1 && new?["result"]?["taskId"] == nil)
        #expect(old?["result"]?["resultType"] == nil && answer(old)?["job"] == 2 && old?["result"]?["taskId"] == nil)
        #expect(answer(try await wire.askTool("job_status", #"{"job":1}"#))?["result"]?["state"] == "waitingForApproval")
        #expect(answer(try await wire.askTool("job_result", #"{"job":1}"#))?["error"]?["code"] == "job.notFinished")
        // With the extension too: only a call that starts a job becomes a task.
        #expect(answer(try await wire.askTool("job_cancel", #"{"job":1}"#, tasks: true))?["result"]?["state"] == "canceled")
        #expect(answer(try await wire.call("job_cancel", #"{"job":2}"#))?["result"]?["state"] == "canceled")
        for job in [1, 2] { #expect(!FileManager.default.fileExists(atPath: try desk.file(job))) }

        let needed: JSONValue = ["requiredCapabilities": ["extensions": ["io.modelcontextprotocol/tasks": [:]]]]
        for method in ["tasks/get", "tasks/update", "tasks/cancel"] {
            let params = #""taskId":"1-x","inputResponses":{}"#, refused = try await wire.ask(method, params)?["error"]
            #expect(refused?["code"] == -32021 && refused?["data"] == needed)
            try wire.send(#"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":{\#(params)}}"#)
            #expect(try await wire.next()?["error"]?["code"] == -32601)
        }
        let dry = try await wire.askTool("dummy_run", #"{"dryRun":true}"#, tasks: true)
        #expect(dry?["result"]?["resultType"] == "complete" && dry?["result"]?["isError"] == false && answer(dry)?["job"]?.intValue == nil)
        await wire.finish()
    }

    @Test func malformedTaskRequestsAreRefused() async throws {
        let desk = try await Desk(), wire = desk.wire()
        let task = try await start(wire)
        func code(_ method: String, _ params: String) async throws -> JSONValue? { try await wire.ask(method, params, tasks: true)?["error"]?["code"] }
        let guesses = ["", "1", "1-", "-1", "../1", "1-\(UUID().uuidString.lowercased())", "2" + task.dropFirst(), "+" + task, task.uppercased(), "99999999999999999999-x",
                       String(repeating: "1", count: 5000)]
        for method in ["tasks/get", "tasks/update", "tasks/cancel"] {
            for params in ["", #""taskId":1"#, #""taskId":null"#] { #expect(try await code(method, params) == -32602, "\(method) \(params)") }
            for guess in guesses { #expect(try await code(method, #""taskId":"\#(guess)","inputResponses":{}"#) == -32602, "\(method) \(guess.prefix(60))") }
        }
        for responses in ["", #","inputResponses":[]"#, #","inputResponses":"yes""#] { #expect(try await code("tasks/update", #""taskId":"\#(task)"\#(responses)"#) == -32602) }
        // Only an object declares the extension.
        try wire.send(#"{"jsonrpc":"2.0","id":1,"method":"tasks/get","params":{"taskId":"\#(task)","_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{"extensions":{"io.modelcontextprotocol/tasks":true}}}}}"#)
        #expect(try await wire.next()?["error"]?["code"] == -32021)
        #expect(await desk.state(1) == "waitingForApproval")

        try FileManager.default.removeItem(at: MCPTask.folder(1, desk.bench.project).url)
        #expect(try await code("tasks/get", #""taskId":"\#(task)""#) == -32602)
        await wire.finish()
    }

    /// Every job state, with a pretend project behind the server.
    @Test func everyStateHasItsStatus() async throws {
        let b = try CommandBench(), row = Mutex<CommandAnswer?>(nil), pause = Mutex(0.0)
        try FileManager.default.createDirectory(at: MCPTask.folder(1, b.project).url, withIntermediateDirectories: true)
        // More than 40 commands, so this is the short mode with four tools.
        let server = MCPServer(registry: CommandRegistry(modules: [ProjectModule.self, DummyTool.self, LongTool.self]), project: b.project) { name, _ in
            if name == "dummy.run" { return CommandAnswer(command: name, output: CommandOutput([:], job: 1)) }
            try? await Task.sleep(for: .seconds(pause.withLock { $0 }))
            return row.withLock { $0 } ?? CommandAnswer(command: name, error: CommandError("project.locked", "Busy."))
        }
        #expect(server.isShort)
        let wire = Wire(server)
        let made = try await wire.askTool("run_write", #"{"command":"dummy.run"}"#, tasks: true)?["result"]
        #expect(made?["resultType"] == "task" && made?["status"] == "working", "\(String(describing: made))")     // also when its state can't be read yet
        let task = try #require(made?["taskId"]?.stringValue)
        for method in ["tasks/get", "tasks/cancel"] { #expect(try await wire.ask(method, #""taskId":"\#(task)""#, tasks: true)?["error"]?["code"] == -32603) }

        let trouble: JSONValue = ["code": "job.notAdded", "message": "No space."]
        let states: [(String, JSONValue, JSONValue, String, Bool?)] = [
            ("waitingForApproval", .null, .null, "working", nil), ("queued", .null, .null, "working", nil), ("running", .null, .null, "working", nil),
            ("paused", .null, .null, "working", nil), ("stopping", .null, .null, "working", nil), ("canceled", .null, .null, "cancelled", nil),
            ("done", .null, .null, "working", nil), ("done", .null, trouble, "completed", true), ("done", "a", .null, "completed", false)]
        for (state, asset, error, status, isError) in states {
            let result: JSONValue = ["state": .string(state), "asset": asset, "error": error, "progress": 1e300, "message": "m"]
            row.withLock { $0 = CommandAnswer(command: "job.status", output: CommandOutput(result)) }
            let seen = try await get(wire, task)
            #expect(seen?["status"] == .string(status) && seen?["result"]?["isError"]?.boolValue == isError, "\(state)")
        }
        row.withLock { $0 = CommandAnswer(command: "job.status", error: CommandError("job.notFound", "Gone.")) }
        #expect(try await wire.ask("tasks/get", #""taskId":"\#(task)""#, tasks: true)?["error"]?["code"] == -32602)

        await wire.finish()

        // A second server for this step alone. With so short a limit, a busy Mac would also be too slow for the steps above.
        var hasty = server
        hasty.timeout = .seconds(1)
        pause.withLock { $0 = 5 }
        let slow = Wire(hasty)
        let late = try await slow.ask("tasks/get", #""taskId":"\#(task)""#, tasks: true)?["error"]
        #expect(late?["code"] == -32603 && late?["message"]?.stringValue?.contains("in time") == true)
        await slow.finish()
        #expect(try await slow.next() == nil)
        withExtendedLifetime(b) {}
    }
}
