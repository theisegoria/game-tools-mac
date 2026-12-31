import Foundation

/// An MCP server over standard input and output: JSON-RPC 2.0, one message per line.
/// It speaks 2025-06-18, below, and 2026-07-28, in MCPStateless.swift. Each request shows which one it uses.
/// It grew from the MCP server in Neural Cloth Studio (Apache-2.0).
/// It checks every call itself, then hands it to `execute`, which runs it here or sends it to the app that owns the project.
public struct MCPServer: Sendable {
    public typealias Execute = @Sendable (String, JSONValue) async -> CommandAnswer
    public static let protocolVersion = "2025-06-18"
    /// Clients put "mcp__gametools__" in front, and the whole name may have 64 characters.
    static let maxToolName = 46
    static let maxListedTools = 40
    static let maxAnswer = 512 * 1024
    static let maxRunning = 32

    let registry: CommandRegistry
    let allowRead: [URL]
    let modules: Set<String>?
    let project: URL?
    let execute: Execute
    var timeout: Duration = .seconds(25)
    var maxLine = 4 * 1024 * 1024
    var serverVersion = "0.1.0"
    private let byTool: [String: Command]

    /// `modules`: ids of the tools to offer; nil offers all. Commands that belong to no tool, such as `asset.list`, are always offered.
    /// `project`: the open project. Relative paths start there. Without it, only `allowRead` can be read.
    /// `execute` finds `"dryRun": true` in the input of a dry run. Take it out with `splitDryRun`.
    public init(registry: CommandRegistry, allowRead: [URL] = [], modules: [String]? = nil, project: URL? = nil, execute: @escaping Execute) {
        self.registry = registry; self.allowRead = allowRead; self.modules = modules.map(Set.init)
        self.project = project; self.execute = execute
        byTool = Dictionary(registry.commands.map { (Self.toolName($0.name), $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Separates the `dryRun` flag from a command's own input.
    public static func splitDryRun(_ input: JSONValue) -> (input: JSONValue, dryRun: Bool) {
        guard case .object(var o) = input, let flag = o.removeValue(forKey: "dryRun") else { return (input, false) }
        return (.object(o), flag.boolValue ?? true)
    }

    // MARK: Tools

    public static func toolName(_ command: String) -> String { command.replacingOccurrences(of: ".", with: "_") }

    /// Commands that clients could not call, because the name is too long, has other characters or is taken. Empty when all is well.
    public func problems() -> [String] {
        var seen: [String: String] = [:], found: [String] = []
        for c in registry.agentCommands {
            let name = Self.toolName(c.name)
            if name.isEmpty || name.utf8.count > Self.maxToolName { found.append("\(c.name): the MCP name must have 1 to \(Self.maxToolName) characters") }
            if !name.utf8.allSatisfy({ $0 < 128 && (isalnum(Int32($0)) != 0 || $0 == 0x5F || $0 == 0x2D) }) { found.append("\(c.name): MCP names use only a-z, 0-9, _ and -") }
            if let other = seen.updateValue(c.name, forKey: name) { found.append("\(c.name): same MCP name as \(other)") }
            if c.input.fields.contains(where: { $0.name == "dryRun" }) { found.append("\(c.name): dryRun is a reserved field") }
        }
        return found
    }

    func isOffered(_ c: Command) -> Bool {
        guard !c.personOnly else { return false }
        guard let modules, let tool = c.name.split(separator: ".").first.map(String.init) else { return true }
        return modules.contains(tool) || !toolIDs.contains(tool)
    }
    /// The tools that can be left out: every module but the project's own.
    private var toolIDs: Set<String> {
        // A plain loop: a key path or closure over these types crashes the Swift 6.4 compiler.
        var ids = Set<String>()
        for module in registry.modules where module.descriptor.id != ProjectModule.descriptor.id { ids.insert(module.descriptor.id) }
        return ids
    }
    public var offered: [Command] { registry.commands.filter(isOffered) }
    var isShort: Bool { offered.count > Self.maxListedTools }

    public func toolList() -> [JSONValue] { isShort ? Self.shortTools : offered.map(Self.describe) }

    static func inputSchema(_ c: Command) -> JSONValue {
        guard c.effect != .read, case .object(var schema) = c.input.jsonSchema else { return c.input.jsonSchema }
        var properties: [String: JSONValue] = [:]
        if case .object(let p)? = schema["properties"] { properties = p }
        properties["dryRun"] = ["type": "boolean", "default": false, "description": "Check everything and report what would happen. Write nothing."]
        schema["properties"] = .object(properties)
        return .object(schema)
    }

    static func annotations(read: Bool, destructive: Bool, openWorld: Bool) -> JSONValue {
        ["readOnlyHint": .bool(read), "destructiveHint": .bool(destructive), "idempotentHint": .bool(read), "openWorldHint": .bool(openWorld)]
    }

    static func annotations(_ c: Command) -> JSONValue {
        // A job adds a new file, so it needs approval for its cost and not because it could destroy something.
        var destructive = c.approval != .never
        if case .job = c.effect { destructive = false }
        return annotations(read: c.effect == .read, destructive: c.effect != .read && destructive, openWorld: c.effect == .network)
    }

    /// GPU jobs have no approval of their own in the list: JobCenter makes each one wait.
    static func needsPerson(_ c: Command) -> Bool { c.approval != .never || c.effect == .job(.gpu) }

    static func describe(_ c: Command) -> JSONValue {
        var text = c.summary
        if case .job = c.effect { text += ". Returns a job number at once" }
        if needsPerson(c) { text += ". Needs a person's approval" }
        return ["name": .string(toolName(c.name)), "title": .string(c.name), "description": .string(text),
                "inputSchema": inputSchema(c), "annotations": annotations(c)]
    }

    static let shortTools: [JSONValue] = {
        func tool(_ name: String, _ about: String, _ properties: [String: JSONValue], _ required: [JSONValue], read: Bool) -> JSONValue {
            ["name": .string(name), "description": .string(about),
             "inputSchema": ["type": "object", "properties": .object(properties), "required": .array(required), "additionalProperties": false],
             "annotations": annotations(read: read, destructive: !read, openWorld: !read)]
        }
        let command: JSONValue = ["type": "string", "description": "Command name from search, such as asset.list"]
        let input: JSONValue = ["type": "object", "description": "Input fields, as describe lists them"]
        return [
            tool("search", "Find commands by words in their name, summary or fields. The best come first. An empty query lists all", ["query": ["type": "string"]], [], read: true),
            tool("describe", "Show one command's input and output fields and what it does", ["command": command], ["command"], read: true),
            tool("run_read", "Run a command that only reads. Refuses every other command", ["command": command, "input": input], ["command"], read: true),
            tool("run_write", "Run a command that writes, starts a job or uses a device",
                 ["command": command, "input": input, "dryRun": ["type": "boolean", "default": false, "description": "Report what would happen. Write nothing."]],
                 ["command"], read: false),
        ]
    }()

    // MARK: Calls

    /// The `result` of one tools/call. nil when there is no such tool.
    func call(_ tool: String, _ arguments: JSONValue) async -> JSONValue? {
        if isShort { return await callShort(tool, arguments) }
        guard let command = byTool[tool] ?? registry.command(tool) else { return nil }
        let (input, dryRun) = Self.splitDryRun(arguments)
        if let flag = arguments["dryRun"], command.effect == .read || flag.boolValue == nil {
            return Self.result(CommandAnswer(command: command.name, error: CommandError("usage.dryRun", "dryRun must be true or false, and only commands that write take it.")))
        }
        return await run(command, input, dryRun: dryRun)
    }

    private func callShort(_ tool: String, _ arguments: JSONValue) async -> JSONValue? {
        func refuse(_ code: String, _ text: String, next: String? = nil) -> JSONValue {
            Self.result(CommandAnswer(command: tool, error: CommandError(code, text, next: next)))
        }
        let known: [String: Set<String>] = ["search": ["query"], "describe": ["command"], "run_read": ["command", "input"], "run_write": ["command", "input", "dryRun"]]
        guard let allowed = known[tool] else {
            guard let c = byTool[tool] ?? registry.command(tool) else { return nil }
            if c.personOnly { return await run(c, .object([:]), dryRun: false) }
            return refuse("usage.shortMode", "Call \(c.name) through \(c.effect == .read ? "run_read" : "run_write").")
        }
        if case .object(let o) = arguments, let extra = o.keys.sorted().first(where: { !allowed.contains($0) }) {
            return refuse("usage.unknownField", "\(tool) has no field \"\(extra.clipped())\".")
        }
        if tool == "search" {
            if let query = arguments["query"], query != .null, query.stringValue == nil { return refuse("usage.wrongType", "query must be text.") }
            return Self.result(search(arguments["query"]?.stringValue ?? ""))
        }
        guard let name = arguments["command"]?.stringValue else { return refuse("usage.missing", "\(tool) needs \"command\".") }
        guard let c = registry.command(name) ?? byTool[name] else {
            return refuse("usage.unknownCommand", "There is no command \"\(name.clipped())\".", next: "Call search.")
        }
        guard isOffered(c) else { return await run(c, .object([:]), dryRun: false) }
        if tool == "describe" {
            return Self.result(CommandAnswer(command: tool, output: CommandOutput([
                "command": .string(c.name), "summary": .string(c.summary), "input": c.input.jsonSchema, "output": c.output.resultSchema,
                "run": c.effect == .read ? "run_read" : "run_write", "needsApproval": .bool(Self.needsPerson(c)), "annotations": Self.annotations(c)])))
        }
        if tool == "run_read", c.effect != .read { return refuse("usage.notReadOnly", "\(c.name) does more than read.", next: "Call run_write.") }
        if tool == "run_write", c.effect == .read { return refuse("usage.readOnly", "\(c.name) only reads.", next: "Call run_read.") }
        if let flag = arguments["dryRun"], flag.boolValue == nil { return refuse("usage.dryRun", "dryRun must be true or false.") }
        return await run(c, arguments["input"] ?? .object([:]), dryRun: arguments["dryRun"]?.boolValue ?? false)
    }

    /// Commands that have every word, or else the ten that fit best.
    private func search(_ query: String) -> CommandAnswer {
        func parts(_ text: String) -> [Substring] { text.split { !$0.isLetter && !$0.isNumber } }
        // "on" is in "undone", so a word of one or two letters counts only when it stands alone.
        func has(_ text: String, _ word: String) -> Bool { word.count > 2 ? text.contains(word) : parts(text).contains { $0 == word } }
        let words = Set(parts(query.clipped(to: 1000).lowercased()).map(String.init))
        let texts = offered.map { c in (command: c, name: c.name.lowercased(), rest: "\(c.summary) \(c.input.fields.map(\.name).joined(separator: " "))".lowercased()) }
        // A word that few commands have says more than "make" or "from". One in the name counts twice.
        var weight: [String: Double] = [:]
        for word in words { weight[word] = 1 / Double(max(1, texts.count { has($0.name, word) || has($0.rest, word) })) }
        let rated = texts.map { text in
            let found = words.filter { has(text.name, $0) || has(text.rest, $0) }
            let score = found.sorted().reduce(0) { $0 + weight[$1, default: 0] * (has(text.name, $1) ? 2 : 1) }
            return (command: text.command, found: found.count, score: score)
        }.sorted { ($1.score, $0.command.name) < ($0.score, $1.command.name) }

        var hits = rated.filter { $0.found == words.count }, notes: [String] = []
        if hits.isEmpty {
            hits = Array(rated.filter { $0.found > 0 }.prefix(10))
            notes = [hits.isEmpty ? "No command fits. Try other words, or an empty query for the whole list." : "No command has all of these words. These have some of them."]
        }
        let rows = hits.map { JSONValue.object(["command": .string($0.command.name), "summary": .string($0.command.summary), "run": $0.command.effect == .read ? "run_read" : "run_write"]) }
        return CommandAnswer(command: "search", output: CommandOutput(["commands": .array(rows)], warnings: notes))
    }

    private func run(_ c: Command, _ input: JSONValue, dryRun: Bool) async -> JSONValue {
        let answer = await answer(c, input, dryRun: dryRun)
        guard c.name.hasSuffix(".preview"), answer.ok, !dryRun else { return Self.result(answer) }
        return PreviewImage.result(answer, project: project)
    }

    /// Every command goes through here, whichever protocol version or method asked for it, so the checks and approval rules are the same for all.
    func answer(_ c: Command, _ input: JSONValue, dryRun: Bool = false) async -> CommandAnswer {
        var checked: JSONValue
        do {
            if !c.personOnly, !isOffered(c) {
                throw CommandError("usage.moduleOff", "\(c.name) belongs to a tool this server was started without.", next: "Start the server with it in --modules.")
            }
            checked = try registry.prepare(c.name, input: input, caller: .agent, projectRoot: project, allowRead: allowRead)
        } catch {
            return CommandAnswer(command: c.name, failure: error)
        }
        if dryRun, case .object(var o) = checked { o["dryRun"] = true; checked = .object(o) }
        var answer = await execute(c.name, checked)
        if answer.ok, !dryRun, c.effect != .read { answer = verified(answer) }
        return answer
    }

    /// Reads every written file back. A write counts only when the bytes on disk match the answer.
    private func verified(_ answer: CommandAnswer) -> CommandAnswer {
        for file in answer.outputs {
            guard let url = Self.url(file.path, project) else {
                return failed(answer, "output.unknownPlace", "\(file.path) could not be checked, because the project folder is not known.")
            }
            do {
                var info = stat()
                guard stat(url.path(percentEncoded: false), &info) == 0 else {
                    return failed(answer, "output.missing", "\(answer.command) reported \(file.path), but it is not there.")
                }
                let isFile = info.st_mode & S_IFMT == S_IFREG
                guard try FileHash.sha256(of: url) == file.sha256, !isFile || Int(info.st_size) == file.size else {
                    return failed(answer, "output.mismatch", "\(file.path) on disk is not what \(answer.command) reported.")
                }
            } catch {
                return failed(answer, "output.unreadable", "\(file.path) could not be read back: \(error.localizedDescription)")
            }
        }
        return answer
    }
    private func failed(_ answer: CommandAnswer, _ code: String, _ text: String) -> CommandAnswer {
        CommandAnswer(command: answer.command, error: CommandError(code, text, next: "Look at the project before trying again."), warnings: answer.warnings)
    }
    static func url(_ path: String, _ project: URL?) -> URL? {
        path.hasPrefix("/") ? URL(filePath: path) : project.map { $0.appending(path: path) }
    }

    func timedOut(_ tool: String) -> JSONValue {
        let checks = ["job.list", "job.status", "asset.list"].filter { registry.command($0).map(isOffered) ?? false }
        let error = CommandError("mcp.timeout", "\(tool) has no answer after \(timeout.formatted(.units(allowed: [.seconds]))). It was not stopped and may still finish.",
                                 next: "Before trying again, check what happened" + (checks.isEmpty ? "." : " with \(checks.joined(separator: " or "))."))
        return Self.result(CommandAnswer(command: tool, error: error))
    }

    static func busy(_ tool: String) -> JSONValue {
        result(CommandAnswer(command: tool, error: CommandError("mcp.busy", "\(maxRunning) commands are still running.", next: "Wait for them, then try again.")))
    }

    static func result(_ answer: CommandAnswer, image: Data? = nil) -> JSONValue {
        var answer = answer
        if let e = answer.error, answer.json().count > maxAnswer {
            answer.error = CommandError(e.code, e.message.clipped(to: 2000), next: e.next?.clipped(to: 2000), log: e.log?.clipped(to: 2000))
        }
        if answer.json().count > maxAnswer {
            answer.result = .object([:])
            answer.warnings = ["The result was too large to send and was left out. Ask for less."]
            if answer.json().count > maxAnswer { answer.outputs = [] }
        }
        // Built from the same bytes, so the text and the structured form always agree.
        let data = answer.json()
        var content: [JSONValue] = [["type": "text", "text": .string(String(decoding: data, as: UTF8.self))]]
        if let image { content.append(["type": "image", "mimeType": "image/png", "data": .string(image.base64EncodedString())]) }
        let structured = (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .object([:])
        return ["content": .array(content), "structuredContent": structured, "isError": .bool(structured["ok"]?.boolValue != true)]
    }

    // MARK: Messages

    enum Reply {
        case none, now(MCPMessage), work(Work)
        /// A stream of notices that stays open (2026-07-28 only), and a request the client no longer wants.
        case listen(id: RequestID), dropped(id: RequestID)
    }
    /// A request that takes time. `run` returns the whole reply. `refuse` returns the one to send instead when there is no room or no time.
    struct Work: Sendable {
        enum Trouble { case busy, late }
        let id: RequestID
        /// When the client cancels, its answer is left out.
        var canBeDropped = false
        /// When the client cancels, the command stops as well.
        var canStop = false
        let refuse: @Sendable (Trouble) -> MCPMessage
        let run: @Sendable () async -> MCPMessage
    }

    static func error(_ id: RequestID, _ code: Int, _ message: String, data: JSONValue? = nil) -> MCPMessage {
        var error: [String: JSONValue] = ["code": .int(code), "message": .string(message)]
        error["data"] = data
        return MCPMessage(body: ["jsonrpc": "2.0", "id": MCPMessage.place, "error": .object(error)], id: id)
    }
    static func answer(_ id: RequestID, _ result: JSONValue) -> MCPMessage { MCPMessage(body: ["jsonrpc": "2.0", "id": MCPMessage.place, "result": result], id: id) }

    /// Decides what one line asks for. Never blocks.
    func read(_ line: Data) -> Reply {
        guard line.contains(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }) else { return .none }
        guard !WireJSON.isTooDeep(line) else { return .now(Self.error(.null, -32600, "Nested too deeply")) }
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: line) else { return .now(Self.error(.null, -32700, "Parse error")) }
        // This protocol version has no batches.
        guard case .object(let o) = message else { return .now(Self.error(.null, -32600, "Invalid Request")) }
        let id = RequestID(o["id"], at: ["id"], in: line)
        if id == nil, o["id"] != nil { return .now(Self.error(.null, -32600, "Invalid Request: id must be a string or a number")) }
        guard o["jsonrpc"] == "2.0", let method = o["method"]?.stringValue else {
            if o["method"] == nil, o["result"] != nil || o["error"] != nil { return .none }   // an answer; this server asks nothing
            return .now(Self.error(id ?? .null, -32600, "Invalid Request"))
        }
        // Notifications get no answer.
        guard let id else {
            if method == "notifications/cancelled", let target = RequestID(o["params"]?["requestId"], at: ["params", "requestId"], in: line) { return .dropped(id: target) }
            return .none
        }
        if let reply = readStateless(id, method, o["params"]) { return reply }
        switch method {
        case "initialize":
            return .now(Self.answer(id, [
                "protocolVersion": .string(Self.protocolVersion), "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": serverInfo,
                "instructions": .string(instructions)]))
        case "ping": return .now(Self.answer(id, .object([:])))
        case "tools/list": return .now(Self.wrongCursor(id, o["params"]) ?? Self.answer(id, ["tools": .array(toolList())]))
        case "tools/call": return toolCall(id, o["params"]) { $0 }
        default: return .now(Self.noMethod(id, method))
        }
    }

    static func noMethod(_ id: RequestID, _ method: String) -> MCPMessage { error(id, -32601, "Method not found: \(method.clipped())") }

    /// The list comes in one piece, so this server never gave out a cursor.
    static func wrongCursor(_ id: RequestID, _ params: JSONValue?) -> MCPMessage? {
        guard let cursor = params?["cursor"], cursor != .null else { return nil }
        return error(id, -32602, "Unknown cursor")
    }

    /// Reading can stop at any point, and an export puts its files in place in one last step.
    /// Every other command could leave half of its work, so it goes on.
    private func canStop(_ tool: String, _ arguments: JSONValue) -> Bool {
        guard let name = isShort ? arguments["command"]?.stringValue : tool, let c = byTool[name] ?? registry.command(name) else { return false }
        return c.effect == .read || c.name == "project.export"
    }

    /// `shape` turns a tool's result into what this protocol version sends.
    func toolCall(_ id: RequestID, _ params: JSONValue?, stateless: Bool = false, shape: @escaping @Sendable (JSONValue) async -> JSONValue) -> Reply {
        guard let tool = params?["name"]?.stringValue else { return .now(Self.error(id, -32602, "The tool name is missing")) }
        let arguments = params?["arguments"] ?? .object([:])
        guard case .object = arguments else { return .now(Self.error(id, -32602, "arguments must be an object")) }
        // 2025-06-18 lets a server answer when it cannot stop.
        let stops = canStop(tool, arguments)
        return .work(Work(id: id, canBeDropped: stateless || stops, canStop: stops, refuse: { trouble in
            let result = trouble == .busy ? Self.busy(tool.clipped()) : timedOut(tool.clipped())
            return Self.answer(id, stateless ? complete(result) : result)
        }, run: {
            guard let result = await call(tool, arguments) else { return Self.error(id, -32602, "Unknown tool: \(tool.clipped())") }
            return Self.answer(id, await shape(result))
        }))
    }

    var serverInfo: JSONValue { ["name": "gametools", "title": "Game Tools", "version": .string(serverVersion)] }

    var instructions: String {
        var parts = [project.map { "Project folder: \($0.path(percentEncoded: false)). Relative paths start there." } ?? "No project is open."]
        if isShort {
            parts.append("Find a command with search, look up its fields with describe, then run it with run_read, or with run_write when it does more than read.")
        }
        parts.append("New files never replace existing ones. Long work returns a job number; GPU jobs wait until a person approves them.")
        parts.append(isShort ? "Check on them with job.status through run_read." : "Check on them with job_status.")
        return parts.joined(separator: " ")
    }

    /// Answers until the input ends, then waits for the calls that are still open.
    /// When `output` is standard output, this process's own standard output goes to standard error from here on,
    /// so that a stray print cannot break the protocol.
    public func serve(input: FileHandle, output: FileHandle) async {
        await withCheckedContinuation { continuation in
            MCPSession(self, input: input, output: output).start { continuation.resume() }
        }
    }
}
