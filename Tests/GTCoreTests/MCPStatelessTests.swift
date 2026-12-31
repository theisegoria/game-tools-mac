import Foundation
import Synchronization
import Testing
@testable import GTCore

extension Wire {
    static func meta(_ version: String = "2026-07-28", tasks: Bool = false) -> String {
        let abilities = tasks ? #"{"extensions":{"io.modelcontextprotocol/tasks":{}}}"# : "{}"
        return #""_meta":{"io.modelcontextprotocol/protocolVersion":"\#(version)","io.modelcontextprotocol/clientInfo":{"name":"t","version":"1"},"io.modelcontextprotocol/clientCapabilities":\#(abilities)}"#
    }
    /// Sends one 2026-07-28 request. `params` are the fields beside `_meta`, such as `"name":"x"`.
    func sendNew(_ method: String, _ params: String = "", tasks: Bool = false, id: Int = 1) throws {
        try send(#"{"jsonrpc":"2.0","id":\#(id),"method":"\#(method)","params":{\#(params)\#(params.isEmpty ? "" : ",")\#(Self.meta(tasks: tasks))}}"#)
    }
    func ask(_ method: String, _ params: String = "", tasks: Bool = false, id: Int = 1) async throws -> JSONValue? {
        try sendNew(method, params, tasks: tasks, id: id)
        return try await next()
    }
    func askTool(_ tool: String, _ arguments: String = "{}", tasks: Bool = false, id: Int = 1) async throws -> JSONValue? {
        try await ask("tools/call", #""name":"\#(tool)","arguments":\#(arguments)"#, tasks: tasks, id: id)
    }
}

/// Protocol 2026-07-28, and how it lives beside 2025-06-18 on one connection.
@Suite(.timeLimit(.minutes(1))) struct MCPStatelessTests {
    private func server(_ b: CommandBench? = nil, execute: MCPServer.Execute? = nil) -> MCPServer {
        let context = commandContext(.agent)
        return MCPServer(registry: commandFakes, project: b?.project, execute: execute ?? { name, input in
            await commandFakes.run(name, input: MCPServer.splitDryRun(input).input, context: context)
        })
    }
    private let serverInfo: JSONValue = ["io.modelcontextprotocol/serverInfo": ["name": "gametools", "title": "Game Tools", "version": "0.1.0"]]

    @Test func worksWithNoHandshake() async throws {
        let wire = Wire(server())
        let called = try await wire.askTool("fake_echo", #"{"label":"hi"}"#)?["result"]
        #expect(called?["resultType"] == "complete" && called?["isError"] == false && called?["_meta"] == serverInfo)
        #expect(called?["structuredContent"]?["result"]?["label"] == "hi" && called?["content"]?.arrayValue?.count == 1)

        let list = try await wire.ask("tools/list")?["result"]
        #expect(list?["resultType"] == "complete" && list?["_meta"] == serverInfo && list?["cacheScope"] == "private")
        #expect(try #require(list?["ttlMs"]?.intValue) >= 0)
        try wire.send(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        let old = try await wire.next()?["result"], tools = try #require(list?["tools"])
        #expect(old == ["tools": tools])      // the same tools, and none of the new fields

        #expect(try await wire.ask("ping")?["error"]?["code"] == -32601)
        await wire.finish()
    }

    @Test func discoverNamesVersionsAndAbilities() async throws {
        let b = try CommandBench(), wire = Wire(server(b))
        try wire.send(#"{"jsonrpc":"2.0","id":"d","method":"server/discover","params":{\#(Wire.meta())}}"#)
        let reply = try await wire.next(), found = reply?["result"]
        #expect(reply?["id"] == "d" && found?["resultType"] == "complete" && found?["_meta"] == serverInfo)
        #expect(found?["supportedVersions"] == ["2026-07-28", "2025-06-18"])
        #expect(found?["capabilities"] == ["tools": ["listChanged": false], "extensions": ["io.modelcontextprotocol/tasks": [:]]])
        #expect(found?["instructions"]?.stringValue?.contains("job_status") == true)
        #expect(found?["ttlMs"]?.intValue != nil && found?["cacheScope"] == "private")
        await wire.finish()

        let bare = Wire(server())       // no project, so no jobs and no tasks
        #expect(try await bare.ask("server/discover")?["result"]?["capabilities"] == ["tools": ["listChanged": false]])
        #expect(try await bare.ask("tasks/get", #""taskId":"1-x""#, tasks: true)?["error"]?["code"] == -32601)
        await bare.finish()
    }

    @Test func versionsAreChecked() async throws {
        let wire = Wire(server())
        for (method, version) in [("server/discover", "1900-01-01"), ("tools/list", "2027-01-01"), ("tools/call", "2025-11-25"), ("anything", "")] {
            try wire.send(#"{"jsonrpc":"2.0","id":3,"method":"\#(method)","params":{\#(Wire.meta(version))}}"#)
            let error = try await wire.next()?["error"]
            #expect(error?["code"] == -32022 && error?["message"] == "Unsupported protocol version", "\(method) \(version)")
            #expect(error?["data"] == ["supported": ["2026-07-28", "2025-06-18"], "requested": .string(version)], "\(method) \(version)")
        }
        // The old version may be named too. Then the answer has its shape.
        try wire.send(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"fake_echo",\#(Wire.meta("2025-06-18"))}}"#)
        let old = try await wire.next()?["result"]
        #expect(old?["isError"] == false && old?["resultType"] == nil && old?["_meta"] == nil)
        // The handshake always means the old version.
        try wire.send(#"{"jsonrpc":"2.0","id":5,"method":"initialize","params":{"protocolVersion":"2026-07-28","capabilities":{},\#(Wire.meta())}}"#)
        let hello = try await wire.next()?["result"]
        #expect(hello?["protocolVersion"] == "2025-06-18" && hello?["resultType"] == nil && hello?["capabilities"] == ["tools": ["listChanged": false]])
        // It does not change what a new request gets.
        #expect(try await wire.ask("tools/list")?["result"]?["resultType"] == "complete")
        #expect(try await wire.call("fake_echo")?["result"]?["resultType"] == nil)
        await wire.finish()
    }

    @Test func malformedRequestsAreRefused() async throws {
        let wire = Wire(server())
        let version = #""io.modelcontextprotocol/protocolVersion":"2026-07-28""#, abilities = #""io.modelcontextprotocol/clientCapabilities""#
        func code(_ method: String, _ params: String) async throws -> JSONValue? {
            try wire.send(#"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":\#(params)}"#)
            return try await wire.next()?["error"]?["code"]
        }
        for params in [#"{"_meta":{\#(version)}}"#, #"{"_meta":{\#(abilities):{}}}"#, #"{"_meta":{\#(version),\#(abilities):[]}}"#,
                       #"{"_meta":{"io.modelcontextprotocol/protocolVersion":7,\#(abilities):{}}}"#, #"{"_meta":{"io.modelcontextprotocol/clientInfo":{}}}"#] {
            #expect(try await code("tools/list", params) == -32602, "\(params)")
        }
        for params in ["{}", "[]", #"{"_meta":"x"}"#, #"{"_meta":{}}"#] { #expect(try await code("server/discover", params) == -32602, "\(params)") }
        try wire.send(#"{"jsonrpc":"2.0","id":1,"method":"server/discover"}"#)
        #expect(try await wire.next()?["error"]?["code"] == -32602)

        #expect(try await wire.ask("tools/call")?["error"]?["code"] == -32602)
        #expect(try await wire.askTool("fake_echo", "[]")?["error"]?["code"] == -32602)
        #expect(try await wire.askTool("nope")?["error"]?["code"] == -32602)
        #expect(try await wire.ask("tools/list", #""cursor":"x""#)?["error"]?["code"] == -32602)
        #expect(try await wire.ask("subscriptions/listen")?["error"]?["code"] == -32602)
        for method in ["resources/list", "logging/setLevel", "tasks/list", "tasks/result"] {
            #expect(try await wire.ask(method, tasks: true)?["error"]?["code"] == -32601, "\(method)")
        }
        let wrong = try await wire.askTool("fake_echo", #"{"x":1}"#)?["result"]
        #expect(wrong?["resultType"] == "complete" && wrong?["isError"] == true && wrong?["structuredContent"]?["error"]?["code"] == "usage.unknownField")
        await wire.finish()
    }

    @Test func approvalIsTheSameInBothVersions() async throws {
        let b = try CommandBench(), host = b.host()
        await (try ProjectStore.create(at: b.project)).close()
        let wire = Wire(server(b) { name, input in
            let (input, dry) = MCPServer.splitDryRun(input)
            return await host.execute(name, input: input, caller: .agent, dryRun: dry)
        })
        func code(_ reply: JSONValue?) -> String? { reply?["result"]?["structuredContent"]?["error"]?["code"]?.stringValue }
        for (tool, arguments, wanted) in [("fake_play", "{}", "approval.required"), ("job_approve", #"{"job":1}"#, "approval.personOnly"), ("project_init", #"{"folder":"x"}"#, "approval.personOnly")] {
            #expect(code(try await wire.call(tool, arguments)) == wanted, "\(tool)")
            for tasks in [false, true] { #expect(code(try await wire.askTool(tool, arguments, tasks: tasks)) == wanted, "\(tool)") }
        }
        await wire.finish()
    }

    /// The new version sends nothing more for a request that the client dropped. The old one still answers for a command that goes on.
    @Test func droppedRequestsGetNoAnswer() async throws {
        let ended = Mutex(0)
        let wire = Wire(server { name, _ in
            try? await Task.sleep(for: .milliseconds(400))
            ended.withLock { $0 += 1 }
            return CommandAnswer(command: name, output: CommandOutput())
        })
        try wire.sendNew("tools/call", #""name":"fake_echo""#, id: 5)
        try wire.send(#"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"fake_play"}}"#)
        for id in ["5", "6", "77", "null", #""5""#] { try wire.send(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":\#(id)}}"#) }
        try wire.send(#"{"jsonrpc":"2.0","method":"notifications/cancelled"}"#)
        #expect(try await wire.next()?["id"] == 6)
        for _ in 0..<200 where ended.withLock({ $0 }) < 2 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(ended.withLock { $0 } == 2)
        #expect(try await wire.ask("tools/list", id: 7)?["id"] == 7)
        await wire.finish()
        #expect(try await wire.next() == nil)
    }

    @Test func slowCallsAreAnsweredInTime() async throws {
        var server = server { name, _ in
            try? await Task.sleep(for: .seconds(1))
            return CommandAnswer(command: name, output: CommandOutput())
        }
        server.timeout = .milliseconds(200)
        let wire = Wire(server), late = try await wire.askTool("fake_echo")?["result"]
        #expect(late?["resultType"] == "complete" && late?["isError"] == true && late?["structuredContent"]?["error"]?["code"] == "mcp.timeout")
        await wire.finish()
        #expect(try await wire.next() == nil)
    }

    @Test func streamsOfNoticesOpenAndClose() async throws {
        let b = try CommandBench(), wire = Wire(server(b)), key = "io.modelcontextprotocol/subscriptionId"
        for id in [1, 2] {
            let start = try await wire.ask("subscriptions/listen", #""notifications":{"toolsListChanged":true}"#, id: id)
            #expect(start?["method"] == "notifications/subscriptions/acknowledged" && start?["id"] == nil)
            #expect(start?["params"] == ["_meta": .object([key: .int(id)]), "notifications": [:]])
        }
        // A long id comes back as it was sent, at both places.
        let long = "12345678901234567890"
        try wire.send(#"{"jsonrpc":"2.0","id":\#(long),"method":"subscriptions/listen","params":{"notifications":{},\#(Wire.meta())}}"#)
        #expect(try await wire.nextLine()?.contains(#""\#(key)":\#(long)}"#) == true)
        try wire.send(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":\#(long)}}"#)
        #expect(try await wire.ask("subscriptions/listen", #""notifications":{"taskIds":["1-x"]}"#, id: 3)?["error"]?["code"] == -32021)
        try wire.send(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#)
        #expect(try await wire.ask("tools/list", id: 4)?["id"] == 4)
        await wire.finish()
        let end = try await wire.next()
        #expect(end?["id"] == 2 && end?["result"]?["resultType"] == "complete" && end?["result"]?["_meta"]?[key] == 2)
        #expect(try await wire.next() == nil)
    }
}
