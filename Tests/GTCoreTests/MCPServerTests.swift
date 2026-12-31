import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
@testable import GTCore

private func fake(_ name: String, _ effect: Effect = .read, input: [Field] = [], approval: Approval = .never, personOnly: Bool = false) -> Command {
    Command(name: name, summary: "Fake \(name)", input: Schema(input), effect: effect, approval: approval, personOnly: personOnly) { value, _ in CommandOutput(value) }
}

private enum CoreFake: ModuleAwareModule {
    static let descriptor = ModuleDescriptor(id: "project", name: "Project", symbol: "folder", accent: 0, toolVersion: "1")
    static let assetKinds: [AssetKind] = []
    static func commands(with modules: [any ToolModule.Type]) -> [Command] {
        [fake("asset.list"), fake("asset.preview", input: [Field("asset", .asset, "Asset", required: true)]),
         fake("asset.remove", .write, input: [Field("asset", .asset, "Asset", required: true)], approval: .unlessByHand),
         fake("job.approve", .write, personOnly: true)]
    }
}
private enum BrickFake: ToolModule {
    static let descriptor = ModuleDescriptor(id: "brick", name: "Brick", symbol: "square", accent: 0, toolVersion: "1")
    static let assetKinds: [AssetKind] = []
    static let commands = [
        fake("brick.read", input: [Field("file", .inputPath, "File", required: true)]),
        fake("brick.make", .write, input: [Field("out", .outputPath, "New file", required: true)]),
        fake("brick.train", .job(.gpu)), fake("brick.bake", .job(.cpu)), fake("brick.play", .device, approval: .always), fake("brick.fetch", .network), fake("brick.preview")]
}
private enum OtherFake: ToolModule {
    static let descriptor = ModuleDescriptor(id: "other", name: "Other", symbol: "square", accent: 0, toolVersion: "1")
    static let assetKinds: [AssetKind] = []
    static let commands = [fake("other.look")]
}
/// Knows the other modules like the project's own one does, but it is a tool.
private enum AwareFake: ModuleAwareModule {
    static let descriptor = ModuleDescriptor(id: "aware", name: "Aware", symbol: "square", accent: 0, toolVersion: "1")
    static let assetKinds: [AssetKind] = []
    static func commands(with modules: [any ToolModule.Type]) -> [Command] { [fake("aware.look")] }
}
private enum ManyFake: ToolModule {
    static let descriptor = ModuleDescriptor(id: "many", name: "Many", symbol: "square", accent: 0, toolVersion: "1")
    static let assetKinds: [AssetKind] = []
    static let commands = (0..<40).map { fake("many.c\($0)") }
}

/// A server on two pipes, and the client's end of them.
final class Wire: Sendable {
    let toServer = Pipe(), fromServer = Pipe()
    private let task: Task<Void, Never>
    private let buffer = Mutex(Data())
    init(_ server: MCPServer) {
        let input = toServer.fileHandleForReading, output = fromServer.fileHandleForWriting
        task = Task { await server.serve(input: input, output: output); try? output.close() }
        _ = fcntl(toServer.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    }
    func send(_ text: String) throws { try toServer.fileHandleForWriting.write(contentsOf: Data((text + "\n").utf8)) }
    /// The next message, or nil at the end or after `seconds`.
    func next(_ seconds: Double = 10) async throws -> JSONValue? {
        try await nextLine(seconds).map { try JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
    }
    func nextLine(_ seconds: Double = 10) async throws -> String? {
        let fd = fromServer.fileHandleForReading.fileDescriptor
        let limit = Date.now.addingTimeInterval(seconds)
        while true {
            let line: Data? = buffer.withLock { b in
                guard let end = b.firstIndex(of: 0x0A) else { return nil }
                defer { b = Data(b[(end + 1)...]) }
                return Data(b[..<end])
            }
            if let line { return String(decoding: line, as: UTF8.self) }
            guard Date.now < limit else { return nil }
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, 0) > 0 else { try await Task.sleep(for: .milliseconds(5)); continue }
            var chunk = [UInt8](repeating: 0, count: 65_536)
            let n = read(fd, &chunk, chunk.count)
            guard n > 0 else { return nil }
            buffer.withLock { $0.append(contentsOf: chunk[0..<n]) }
        }
    }
    func call(_ tool: String, _ arguments: String = "{}", id: Int = 1) async throws -> JSONValue? {
        try send(#"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(arguments)}}"#)
        return try await next()
    }
    func finish() async { try? toServer.fileHandleForWriting.close(); await task.value }
}

private struct Place: ~Copyable {
    let base: URL, project: URL
    init() throws {
        base = URL(filePath: NSTemporaryDirectory()).appending(path: "gt-mcp-\(UUID().uuidString)")
        project = base.appending(path: "Project")
        for name in ["Project/Exports", "Allowed", "Secret"] {
            try FileManager.default.createDirectory(at: base.appending(path: name), withIntermediateDirectories: true)
        }
        for name in ["Project/in.txt", "Allowed/ok.txt", "Secret/s.txt"] { try Data(name.utf8).write(to: base.appending(path: name)) }
    }
    deinit { try? FileManager.default.removeItem(at: base) }
    func server(_ modules: [any ToolModule.Type] = [CoreFake.self, BrickFake.self, OtherFake.self], only: [String]? = nil,
                execute: @escaping MCPServer.Execute = { name, input in CommandAnswer(command: name, output: CommandOutput(input)) }) -> MCPServer {
        MCPServer(registry: CommandRegistry(modules: modules), allowRead: [base.appending(path: "Allowed")], modules: only, project: project, execute: execute)
    }
}
private func code(_ reply: JSONValue?) -> String? { reply?["result"]?["structuredContent"]?["error"]?["code"]?.stringValue }
private func body(_ reply: JSONValue?) -> JSONValue? { reply?["result"]?["structuredContent"]?["result"] }
private func isError(_ reply: JSONValue?) -> Bool? { reply?["result"]?["isError"]?.boolValue }

@Suite(.timeLimit(.minutes(1))) struct MCPServerTests {
    @Test func handshakePingAndNotifications() async throws {
        let place = try Place(), wire = Wire(place.server())
        try wire.send(#"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"2026-07-28","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
        let hello = try await wire.next()
        #expect(hello?["id"] == "a")
        #expect(hello?["result"]?["protocolVersion"] == "2025-06-18")
        #expect(hello?["result"]?["serverInfo"]?["name"] == "gametools")
        try wire.send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        try wire.send(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":9}}"#)
        try wire.send(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#)
        #expect(try await wire.next() == ["jsonrpc": "2.0", "id": 2, "result": [:]])
        await wire.finish()
        #expect(try await wire.next() == nil)
    }

    @Test func listShowsSchemasAndAnnotations() async throws {
        let place = try Place(), server = place.server(), wire = Wire(server)
        try wire.send(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
        let tools = try #require(try await wire.next()?["result"]?["tools"]?.arrayValue)
        await wire.finish()
        let byName = Dictionary(uniqueKeysWithValues: tools.map { ($0["name"]!.stringValue!, $0) })
        #expect(byName.keys.sorted() == ["asset_list", "asset_preview", "asset_remove", "brick_bake", "brick_fetch", "brick_make", "brick_play", "brick_preview", "brick_read", "brick_train", "other_look"])
        func hints(_ n: String) -> [Bool?] { ["readOnlyHint", "destructiveHint", "idempotentHint", "openWorldHint"].map { byName[n]?["annotations"]?[$0]?.boolValue } }
        #expect(hints("asset_list") == [true, false, true, false])
        #expect(hints("asset_remove") == [false, true, false, false])
        #expect(hints("brick_make") == [false, false, false, false])
        #expect(hints("brick_train") == [false, false, false, false])
        #expect(hints("brick_play") == [false, true, false, false])
        #expect(hints("brick_fetch") == [false, false, false, true])
        #expect(byName["brick_make"]?["inputSchema"]?["properties"]?["dryRun"]?["type"] == "boolean")
        #expect(byName["brick_make"]?["inputSchema"]?["required"] == ["out"])
        #expect(byName["brick_read"]?["inputSchema"]?["properties"]?["dryRun"] == nil)
        #expect(server.problems().isEmpty)
        // A GPU job waits although the list gives it no approval of its own.
        let waits = Set(byName.filter { $0.value["description"]?.stringValue?.contains("Needs a person's approval") == true }.keys)
        #expect(waits == ["asset_remove", "brick_play", "brick_train"])
    }

    @Test func describeSaysWhatWaitsForAPerson() async throws {
        let place = try Place(), wire = Wire(place.server([CoreFake.self, BrickFake.self, ManyFake.self]))
        for (name, waits) in [("brick.train", true), ("brick.bake", false), ("asset.remove", true), ("asset.list", false), ("brick.make", false)] {
            #expect(body(try await wire.call("describe", #"{"command":"\#(name)"}"#))?["needsApproval"] == .bool(waits), "\(name)")
        }
        await wire.finish()
    }

    @Test func problemsFindBadNames() {
        enum Bad: ToolModule {
            static let descriptor = ModuleDescriptor(id: "bad", name: "Bad", symbol: "x", accent: 0, toolVersion: "1")
            static let assetKinds: [AssetKind] = []
            static let commands = [fake("a.b_c"), fake("a.b.c"), fake("a.é"), fake("a." + String(repeating: "x", count: 60)), fake("a.dry", .write, input: [Field("dryRun", .bool, "x")])]
        }
        let server = MCPServer(registry: CommandRegistry(modules: [Bad.self])) { n, _ in CommandAnswer(command: n, output: CommandOutput()) }
        #expect(server.problems().count == 4)
    }

    @Test func callReturnsTheSameTextAndStructure() async throws {
        let place = try Place(), wire = Wire(place.server())
        let reply = try await wire.call("asset_list")
        #expect(isError(reply) == false)
        let structured = try #require(reply?["result"]?["structuredContent"])
        #expect(structured["ok"] == true && structured["command"] == "asset.list")
        let text = try #require(reply?["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) == structured)
        #expect(try await wire.call("nope")?["error"]?["code"] == -32602)
        #expect(code(try await wire.call("asset_list", #"{"x":1}"#)) == "usage.unknownField")
        #expect(code(try await wire.call("asset_list", #"{"dryRun":true}"#)) == "usage.dryRun")
        #expect(code(try await wire.call("asset_remove", #"{"asset":"a","dryRun":"yes"}"#)) == "usage.dryRun")
        #expect(try await wire.call("asset_list", "[]")?["error"]?["code"] == -32602)
        await wire.finish()
    }

    @Test func dryRunReachesExecute() async throws {
        let place = try Place()
        let wire = Wire(place.server { name, input in
            let (own, dry) = MCPServer.splitDryRun(input)
            return CommandAnswer(command: name, output: CommandOutput(["own": own, "dry": .bool(dry)]))
        })
        let dry = try await wire.call("asset_remove", #"{"asset":"a","dryRun":true}"#)?["result"]?["structuredContent"]?["result"]
        #expect(dry == ["own": ["asset": "a"], "dry": true])
        let real = try await wire.call("asset_remove", #"{"asset":"a"}"#)?["result"]?["structuredContent"]?["result"]
        #expect(real == ["own": ["asset": "a"], "dry": false])
        await wire.finish()
    }

    @Test func personOnlyAndUnusedModulesAreRefused() async throws {
        let place = try Place(), ran = Mutex(0)
        let server = place.server(only: ["brick"]) { n, _ in ran.withLock { $0 += 1 }; return CommandAnswer(command: n, output: CommandOutput()) }
        #expect(!server.offered.contains { $0.name == "other.look" || $0.name == "job.approve" })
        #expect(server.offered.contains { $0.name == "asset.list" })
        let wire = Wire(server)
        for name in ["job_approve", "job.approve"] { #expect(code(try await wire.call(name)) == "approval.personOnly") }
        #expect(code(try await wire.call("other_look")) == "usage.moduleOff")
        await wire.finish()
        #expect(ran.withLock { $0 } == 0)
    }

    @Test func pathsOutsideAreRefused() async throws {
        let place = try Place(), base = place.base.path, fm = FileManager.default
        try fm.createSymbolicLink(atPath: base + "/Project/link", withDestinationPath: base + "/Secret")
        try fm.createSymbolicLink(atPath: base + "/Project/file", withDestinationPath: base + "/Secret/s.txt")
        try fm.createSymbolicLink(atPath: base + "/Project/dangling", withDestinationPath: base + "/Secret/new")
        try fm.createDirectory(atPath: base + "/Project-other", withIntermediateDirectories: true)
        try Data("x".utf8).write(to: URL(filePath: base + "/Project-other/x.txt"))
        let calls = Mutex(0)
        let wire = Wire(place.server { n, input in calls.withLock { $0 += 1 }; return CommandAnswer(command: n, output: CommandOutput(input)) })
        func read(_ path: String) async throws -> JSONValue? { try await wire.call("brick_read", #"{"file":"\#(path)"}"#) }
        func make(_ path: String) async throws -> JSONValue? { try await wire.call("brick_make", #"{"out":"\#(path)"}"#) }

        for path in ["../Secret/s.txt", base + "/Secret/s.txt", base + "/Project/../Secret/s.txt", base.uppercased() + "/SECRET/S.TXT",
                     base + "/project/../secret/s.txt", "link/s.txt", "LINK/s.txt", "file", base + "/Allowed/../Secret/s.txt",
                     base + "/Project-other/x.txt", "../Secret/missing.txt", "dangling", "/etc/passwd", "/dev/zero"] {
            let reply = try await read(path)
            #expect(isError(reply) == true && code(reply) == "path.notAllowed", "\(path)")
        }
        for path in ["../new.txt", base + "/Secret/new.txt", "link/new.txt", "LINK/new.txt", "dangling", "dangling/new.txt", "Exports/../../new.txt",
                     base + "/PROJECT-other/new.txt"] {
            #expect(code(try await make(path)) == "path.outsideProject", "\(path)")
        }
        for path in ["in.txt", "IN.TXT"] { #expect(code(try await make(path)) == "file.exists", "\(path)") }
        for path in [".gametools/x", ".GameTools/x"] { #expect(code(try await make(path)) == "path.reserved", "\(path)") }
        #expect(calls.withLock { $0 } == 0)

        for path in ["in.txt", "IN.TXT", base + "/Allowed/ok.txt", base + "/allowed/OK.txt"] {
            let reply = try await read(path)
            #expect(isError(reply) == false, "\(path)")
            let used = try #require(reply?["result"]?["structuredContent"]?["result"]?["file"]?.stringValue)
            #expect(used.hasSuffix("/Project/in.txt") || used.hasSuffix("/Allowed/ok.txt"))
        }
        #expect(isError(try await make("Exports/new.txt")) == false)
        await wire.finish()
    }

    @Test func writtenFilesAreReadBack() async throws {
        let place = try Place(), project = place.project
        let good = try FileHash.sha256(of: project.appending(path: "in.txt"))
        let mode = Mutex(0)
        let wire = Wire(place.server { name, _ in
            let file = mode.withLock { m in
                defer { m += 1 }
                return [OutputFile(path: "in.txt", size: 14, sha256: good), OutputFile(path: "in.txt", size: 14, sha256: String(repeating: "0", count: 64)),
                        OutputFile(path: "in.txt", size: 13, sha256: good), OutputFile(path: "gone.txt", size: 1, sha256: good)][m]
            }
            return CommandAnswer(command: name, output: CommandOutput(outputs: [file]))
        })
        let answers = [try await wire.call("brick_make", #"{"out":"a"}"#), try await wire.call("brick_make", #"{"out":"a"}"#),
                       try await wire.call("brick_make", #"{"out":"a"}"#), try await wire.call("brick_make", #"{"out":"a"}"#)]
        #expect(answers.map(code) == [nil, "output.mismatch", "output.mismatch", "output.missing"])
        #expect(answers.map(isError) == [false, true, true, true])
        await wire.finish()
    }

    @Test func shortMode() async throws {
        let place = try Place()
        let server = place.server([CoreFake.self, BrickFake.self, ManyFake.self])
        #expect(server.toolList().map { $0["name"] } == ["search", "describe", "run_read", "run_write"])
        #expect(server.toolList().map { $0["annotations"]?["readOnlyHint"] } == [true, true, true, false])
        let wire = Wire(server)
        let found = try await wire.call("search", #"{"query":"BRICK make"}"#)?["result"]?["structuredContent"]?["result"]?["commands"]
        #expect(found?.arrayValue?.count == 1 && found?.arrayValue?.first?["run"] == "run_write")
        let all = try await wire.call("search")?["result"]?["structuredContent"]?["result"]?["commands"]?.arrayValue
        #expect(all?.count == 50 && all?.contains { $0["command"] == "job.approve" } == false)
        #expect(try await wire.call("describe", #"{"command":"brick.read"}"#)?["result"]?["structuredContent"]?["result"]?["input"]?["required"] == ["file"])
        #expect(isError(try await wire.call("run_read", #"{"command":"brick.read","input":{"file":"in.txt"}}"#)) == false)
        #expect(code(try await wire.call("run_read", #"{"command":"brick.read","input":{"file":"../Secret/s.txt"}}"#)) == "path.notAllowed")
        for name in ["brick.make", "brick.train", "brick.play", "brick.fetch"] {
            #expect(code(try await wire.call("run_read", #"{"command":"\#(name)"}"#)) == "usage.notReadOnly")
        }
        #expect(isError(try await wire.call("run_write", #"{"command":"brick.make","input":{"out":"a"}}"#)) == false)
        #expect(code(try await wire.call("run_write", #"{"command":"asset.list"}"#)) == "usage.readOnly")
        for tool in ["run_write", "run_read", "describe"] { #expect(code(try await wire.call(tool, #"{"command":"job.approve"}"#)) == "approval.personOnly") }
        #expect(code(try await wire.call("job_approve")) == "approval.personOnly")
        #expect(code(try await wire.call("brick_make", #"{"out":"a"}"#)) == "usage.shortMode")
        await wire.finish()
    }

    /// The first answer explains the four tools, because a client shows only their names.
    @Test func instructionsFitTheTools() throws {
        let place = try Place()
        let short = place.server([CoreFake.self, BrickFake.self, ManyFake.self]).instructions, long = place.server().instructions
        for word in ["search", "describe", "run_read", "run_write", "job.status"] { #expect(short.contains(word), "\(word)") }
        #expect(!short.contains("job_status") && long.contains("job_status") && !long.contains("run_read"))
    }

    @Test func searchPutsTheBestFirst() async throws {
        let place = try Place(), server = place.server([ProjectModule.self, BrickFake.self, ManyFake.self]), wire = Wire(server)
        func search(_ query: String) async throws -> (names: [String], warnings: Int) {
            let reply = try await wire.call("search", String(decoding: (["query": .string(query)] as JSONValue).data(), as: UTF8.self))
            #expect(isError(reply) == false)
            return (body(reply)?["commands"]?.arrayValue?.compactMap { $0["command"]?.stringValue } ?? [],
                    reply?["result"]?["structuredContent"]?["warnings"]?.arrayValue?.count ?? 0)
        }
        // Not one command has all of these words.
        let job = try await search("please check on a job")
        #expect(Set(job.names.prefix(4)) == ["job.cancel", "job.list", "job.result", "job.status"] && job.warnings == 1, "\(job)")
        // 40 commands have "many".
        let many = try await search("too many zebras")
        #expect(many.names.count == 10 && many.warnings == 1, "\(many)")
        let export = try await search("write the files out: export")
        #expect(export.names.first == "project.export", "\(export)")
        // With all words found, only those, and a name before a summary.
        let list = try await search("list")
        #expect(Set(list.names.prefix(2)) == ["asset.list", "job.list"] && list.warnings == 0, "\(list)")
        #expect(try await search("job_status").names == ["job.status"])
        let nothing = try await search("zebra quux")
        #expect(nothing.names.isEmpty && nothing.warnings == 1)
        for wrong in ["5", "[]", "true"] { #expect(code(try await wire.call("search", #"{"query":\#(wrong)}"#)) == "usage.wrongType") }
        #expect(body(try await wire.call("search", #"{"query":null}"#))?["commands"]?.arrayValue?.count == server.offered.count)
        await wire.finish()
    }

    /// `--modules` leaves out a tool that knows the other modules, too. The project's own commands stay.
    @Test func onlyTheProjectIsAlwaysThere() throws {
        let place = try Place(), modules: [any ToolModule.Type] = [CoreFake.self, BrickFake.self, AwareFake.self]
        #expect(!place.server(modules, only: ["brick"]).offered.contains { $0.name == "aware.look" })
        let own = place.server(modules, only: ["aware"]).offered.map(\.name)
        #expect(own == ["asset.list", "asset.preview", "asset.remove", "aware.look"])
    }

    /// A text from outside can have megabytes. The answer must come at once and stay small.
    @Test func longTextsAreCutAndQuick() async throws {
        let place = try Place(), long = String(repeating: "x", count: 1_000_000)
        // One visible character with a million marks on it.
        let tall = "e" + String(repeating: "\u{301}", count: 500_000)
        let wire = Wire(place.server { n, input in
            CommandAnswer(command: n, error: CommandError("asset.notFound", "There is no asset called \(input["asset"]?.stringValue ?? "")."), warnings: [input["asset"]?.stringValue ?? ""])
        }), short = Wire(place.server([CoreFake.self, BrickFake.self, ManyFake.self]))
        let start = ContinuousClock.now
        var replies: [JSONValue?] = []
        for text in [long, tall] {
            replies.append(try await wire.call("asset_list", #"{"\#(text)":1}"#))
            #expect(code(replies.last!) == "usage.unknownField")
            replies.append(try await wire.call("brick_read", #"{"file":"/\#(text)"}"#))
            #expect(code(replies.last!) == "path.notAllowed")
            replies.append(try await wire.call("brick_make", #"{"out":"/\#(text)"}"#))
            #expect(code(replies.last!) == "path.outsideProject")
            replies.append(try await wire.call(text))
            #expect(replies.last!?["error"]?["code"] == -32602)
            // The text of an error that a command wrote.
            replies.append(try await wire.call("asset_remove", #"{"asset":"\#(text)"}"#))
            #expect(code(replies.last!) == "asset.notFound")
            replies.append(try await short.call("describe", #"{"command":"\#(text)"}"#))
            #expect(code(replies.last!) == "usage.unknownCommand")
            replies.append(try await short.call("search", #"{"\#(text)":1}"#))
            #expect(code(replies.last!) == "usage.unknownField")
            replies.append(try await short.call("search", #"{"query":"\#(text)"}"#))
        }
        let seconds = (ContinuousClock.now - start) / .seconds(1)
        #expect(seconds < 16, "\(seconds) s for \(replies.count) calls")
        for reply in replies { #expect(try #require(reply).data().count < 40_000) }
        await wire.finish(); await short.finish()
    }

    /// Int and Double would change these. The strange cases must not confuse the search for the number's text.
    @Test func anIdComesBackAsItWasSent() async throws {
        let place = try Place(), wire = Wire(place.server())
        func reply(_ line: String) async throws -> String { try wire.send(line); return try await wire.nextLine() ?? "" }
        for id in ["12345678901234567890", "340282366920938463463374607431768211456123", "-9223372036854775809", "1.50", "1e3", "7", #""a\"b""#, #""12345678901234567890""#] {
            #expect(try await reply(#"{"jsonrpc":"2.0","id":\#(id),"method":"ping"}"#) == #"{"id":\#(id),"jsonrpc":"2.0","result":{}}"#)
            #expect(try await reply(#"{"method":"nope", "params":{"id":1,"a":[{"id":2},"}\\",3]} , "id" : \#(id) ,"jsonrpc":"2.0"}"#).contains(#""id":\#(id),"#), "\(id)")
            #expect(try await reply(#"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"asset_list"}}"#).hasPrefix(#"{"id":\#(id),"#), "\(id)")
        }
        #expect(try await reply(#"{"jsonrpc":"2.0","\u0069d":12345678901234567890,"method":"ping"}"#).hasPrefix(#"{"id":12345678901234567890,"#))
        await wire.finish()
    }

    /// The list comes in one piece, so nobody can have a cursor.
    @Test func aCursorIsRefused() async throws {
        let place = try Place(), wire = Wire(place.server())
        for (cursor, refused) in [(#""x""#, true), ("5", true), ("null", false)] {
            try wire.send(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"cursor":\#(cursor)}}"#)
            let reply = try await wire.next()
            #expect((reply?["error"]?["code"] == -32602) == refused && (reply?["result"]?["tools"] != nil) == !refused, "\(cursor)")
        }
        await wire.finish()
    }

    /// Reading and exporting stop when the client cancels. Whatever could leave half of its work goes on.
    @Test(arguments: [true, false]) func cancelingStopsWhatCanStop(_ isShort: Bool) async throws {
        let place = try Place(), ended = Mutex<[String: Bool]>([:]), began = Mutex(0)
        let modules: [any ToolModule.Type] = [ProjectModule.self, BrickFake.self] + (isShort ? [ManyFake.self] : [])
        let wire = Wire(place.server(modules) { name, _ in
            began.withLock { $0 += 1 }
            for _ in 0..<40 where !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
            let stopped = Task.isCancelled
            ended.withLock { $0[name] = stopped }
            return CommandAnswer(command: name, output: CommandOutput())
        })
        let calls = [("asset.list", "{}"), ("project.export", #"{"profile":"unity"}"#), ("brick.make", #"{"out":"a"}"#)]
        for (id, (name, input)) in calls.enumerated() {
            let call = isShort ? #""name":"\#(name == "asset.list" ? "run_read" : "run_write")","arguments":{"command":"\#(name)","input":\#(input)}"#
                : #""name":"\#(MCPServer.toolName(name))","arguments":\#(input)"#
            try wire.send(#"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{\#(call)}}"#)
        }
        for _ in 0..<500 where began.withLock({ $0 }) < 3 { try await Task.sleep(for: .milliseconds(10)) }
        for id in 0..<3 { try wire.send(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":\#(id)}}"#) }
        // Only the write is still answered in this version of the protocol.
        #expect(try await wire.next()?["id"] == 2)
        await wire.finish()
        #expect(try await wire.next() == nil)
        for _ in 0..<500 where ended.withLock({ $0.count }) < 3 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(ended.withLock { $0 } == ["asset.list": true, "project.export": true, "brick.make": false])
    }

    @Test func slowCallTimesOutAndPingsStillWork() async throws {
        let place = try Place(), finished = Mutex(false)
        var server = place.server { name, _ in
            try? await Task.sleep(for: .seconds(1.5))
            finished.withLock { $0 = true }
            return CommandAnswer(command: name, output: CommandOutput())
        }
        #expect(server.timeout < .seconds(30))
        server.timeout = .milliseconds(600)
        let wire = Wire(server)
        try wire.send(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"asset_list"}}"#)
        try wire.send(#"{"jsonrpc":"2.0","id":8,"method":"ping"}"#)
        #expect(try await wire.next()?["id"] == 8)
        let late = try await wire.next()
        #expect(late?["id"] == 7 && code(late) == "mcp.timeout" && isError(late) == true)
        #expect(!finished.withLock { $0 })
        for _ in 0..<200 where !finished.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(finished.withLock { $0 })
        await wire.finish()
        #expect(try await wire.next() == nil)      // no second answer
    }

    /// Commands that block every Swift concurrency thread must not hold up a ping or a time limit.
    /// It stalls the whole test process, so script/test.sh runs it alone.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GT_ALONE"] != nil, "script/test.sh runs this alone")) func blockedThreadsDoNotBlockPings() async throws {
        let place = try Place()
        var server = place.server { name, _ in
            func block() { Thread.sleep(forTimeInterval: 1.5) }
            block()
            return CommandAnswer(command: name, output: CommandOutput())
        }
        server.timeout = .milliseconds(400)
        let ready = server
        // Read on a plain thread, because this test's own tasks are stuck too.
        let (order, seconds) = await withCheckedContinuation { (c: CheckedContinuation<([Int], Double), Never>) in
            Thread.detachNewThread {
                let to = Pipe(), from = Pipe()
                MCPSession(ready, input: to.fileHandleForReading, output: from.fileHandleForWriting).start { try? from.fileHandleForWriting.close() }
                let start = Date.now
                for id in 1...20 { to.fileHandleForWriting.write(Data(#"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"asset_list"}}"#.utf8 + [10])) }
                to.fileHandleForWriting.write(Data(#"{"jsonrpc":"2.0","id":99,"method":"ping"}"#.utf8 + [10]))
                try? to.fileHandleForWriting.close()
                let all = from.fileHandleForReading.readDataToEndOfFile()
                let ids = all.split(separator: 10).compactMap { try? JSONDecoder().decode(JSONValue.self, from: $0)["id"]?.intValue }
                c.resume(returning: (ids, Date.now.timeIntervalSince(start)))
            }
        }
        #expect(order.first == 99 && order.count == 21)
        #expect(seconds < 1.4)
    }

    @Test func badInputIsAnswered() async throws {
        let place = try Place()
        var server = place.server()
        server.maxLine = 200_000
        let wire = Wire(server)
        func codeFor(_ text: String) async throws -> JSONValue? { try wire.send(text); return try await wire.next()?["error"]?["code"] }
        #expect(try await codeFor("{oops") == -32700)
        #expect(try await codeFor("\u{1}\u{2}") == -32700)
        #expect(try await codeFor(#"[{"jsonrpc":"2.0","id":1,"method":"ping"}]"#) == -32600)
        #expect(try await codeFor(#"{"id":1,"method":"ping"}"#) == -32600)
        #expect(try await codeFor(#"{"jsonrpc":"2.0","id":null,"method":"ping"}"#) == -32600)
        #expect(try await codeFor(#"{"jsonrpc":"2.0","id":1,"method":"resources/list"}"#) == -32601)
        #expect(try await codeFor(#"{"jsonrpc":"2.0","id":1,"method":"tools/call"}"#) == -32602)
        #expect(try await codeFor(String(repeating: "[", count: 100_000)) == -32600)
        #expect(try await codeFor(String(repeating: "x", count: 1_000_000)) == -32600)
        try wire.send("")
        try wire.send(#"{"jsonrpc":"2.0","id":5,"result":{}}"#)
        try wire.send("{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"ping\"}\r")
        #expect(try await wire.next()?["id"] == 3)
        await wire.finish()
    }

    @Test func closedOutputEndsTheServer() async throws {
        let place = try Place(), wire = Wire(place.server())
        try wire.fromServer.fileHandleForReading.close()
        try wire.send(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#)
        await wire.finish()
    }

    @Test func largeResultsAreLeftOut() async throws {
        let place = try Place()
        let wire = Wire(place.server { n, _ in CommandAnswer(command: n, output: CommandOutput(["text": .string(String(repeating: "x", count: 2_000_000))])) })
        let reply = try await wire.call("asset_list")
        #expect(try #require(reply).data().count < 10_000)
        #expect(reply?["result"]?["structuredContent"]?["warnings"]?.arrayValue?.count == 1)
        await wire.finish()
    }

    /// Every tool has a preview of its own, and its picture must arrive as a picture.
    @Test func everyPreviewSendsItsPicture() async throws {
        let place = try Place()
        try CommandFake.png(40, 20).write(to: place.project.appending(path: "Exports/p.png"))
        let wire = Wire(place.server { name, _ in CommandAnswer(command: name, output: CommandOutput(["path": "Exports/p.png"])) })
        for (tool, pictures) in [("brick_preview", 1), ("asset_preview", 1), ("asset_list", 0)] {
            let content = try await wire.call(tool, tool == "asset_preview" ? #"{"asset":"a"}"# : "{}")?["result"]?["content"]?.arrayValue
            #expect(content?.count { $0["type"] == "image" } == pictures, "\(tool)")
        }
        await wire.finish()
    }

    @Test func previewReturnsASmallPNG() async throws {
        let place = try Place()
        // Noise does not compress, so this also needs the size limit.
        let context = try #require(CGContext(data: nil, width: 1600, height: 800, bitsPerComponent: 8, bytesPerRow: 6400, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        arc4random_buf(context.data!, 6400 * 800)
        let png = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        let data = png as Data
        try data.write(to: place.project.appending(path: "Exports/p.png"))
        let mode = Mutex(0)
        let wire = Wire(place.server { name, _ in
            let results: [JSONValue] = [["png": .string(data.base64EncodedString())], ["path": "Exports/p.png"], ["png": "AAAA"], [:]]
            return CommandAnswer(command: name, output: CommandOutput(mode.withLock { m in defer { m += 1 }; return results[m] }))
        })
        for round in 0..<4 {
            let result = try await wire.call("asset_preview", #"{"asset":"a"}"#)?["result"]
            let content = try #require(result?["content"]?.arrayValue)
            #expect(result?["structuredContent"]?["result"]?["png"] == nil)
            if round > 1 { #expect(content.count == 1 && result?["structuredContent"]?["warnings"]?.arrayValue?.count == 1); continue }
            try #require(content.count == 2)
            #expect(content[1]["type"] == "image" && content[1]["mimeType"] == "image/png")
            let image = try #require(Data(base64Encoded: content[1]["data"]!.stringValue!))
            #expect(image.count <= PreviewImage.maxBytes)
            let source = try #require(CGImageSourceCreateWithData(image as CFData, nil))
            let size = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(size.width <= 1024 && size.width == size.height * 2)
        }
        await wire.finish()
    }
}
