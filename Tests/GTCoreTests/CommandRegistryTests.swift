import Foundation
import Testing
@testable import GTCore

@Suite struct CommandRegistryTests {
    @Test func listHasNoMistakes() { #expect(commandFakes.problems() == []) }

    @Test func mistakesAreFound() {
        enum Bad: ToolModule {
            static let descriptor = ModuleDescriptor(id: "bad", name: "", symbol: "", accent: 0, toolVersion: "")
            static let assetKinds: [AssetKind] = []
            static func make(_ name: String, _ fields: [Field], _ effect: Effect = .read) -> Command { Command(name: name, summary: "", input: Schema(fields), effect: effect) { _, _ in CommandOutput() } }
            static let commands = [make("bad.a", []), make("bad.a", []), make("bad", []), make("mcp.x", []), make("bad.p", [Field("project", .string, "")]),
                                   make("bad.q", [Field("a", .string, "", position: 1)]), make("bad.r", [Field("a", .string, "", position: 0), Field("b", .string, "", required: true, position: 1)]),
                                   make("bad.job", [], .job(.cpu)),
                                   make("bad.text", [Field("a", .string, "A folder to read"), Field("inputFiles", .list, ""), Field("profile", .string, "A style"), Field("ok", .string, "Name of the file")])]
        }
        #expect(CommandRegistry(modules: [Bad.self]).problems(plainText: ["bad.text.ok"]).count == 9)
        #expect(CommandRegistry(modules: [Bad.self]).problems(plainText: ["bad.text.ok", "bad.gone.x"]).count == 10)
    }

    /// Help, the document and MCP show every command with the same fields.
    @Test func everyCommandIsEverywhere() throws {
        let help = HelpText(registry: commandFakes), document = CommandDocument(registry: commandFakes).markdown()
        let tools = MCPServer(registry: commandFakes, execute: { n, _ in CommandAnswer(command: n, output: CommandOutput()) }).toolList()
        let overview = help.overview()
        #expect(commandFakes.commands.count == 35)
        for c in commandFakes.commands {
            let names = Set(c.input.fields.map(\.name))
            let words = c.name.split(separator: ".").map(String.init)
            #expect(overview.contains("  \(words.joined(separator: " ")) "), "\(c.name)")

            let page = try help.page(words)
            let usage = String(page.prefix { $0 != "\n" })
            for n in names { #expect(usage.contains("--\(n)") || usage.contains("<\(n)>") || usage.contains("[\(n)]"), "\(c.name) \(n)") }

            let section = try #require(document.components(separatedBy: "\n### ").first { $0.hasPrefix(c.name + "\n") }).components(separatedBy: "\n## ")[0]
            let input = section.components(separatedBy: "| Input |").dropFirst().first?.components(separatedBy: "| Result |")[0] ?? ""
            #expect(Set(input.matches(of: /\n\| `(\w+)` \|/).map { String($0.1) }) == names, "\(c.name)")

            let tool = tools.first { $0["name"]?.stringValue == MCPServer.toolName(c.name) }
            #expect((tool == nil) == c.personOnly, "\(c.name)")
            if case .object(let p)? = tool?["inputSchema"]?["properties"] { #expect(Set(p.keys).subtracting(["dryRun"]) == names, "\(c.name)") }
        }
        #expect(commandFakes.commands.filter(\.personOnly).map(\.name) == ["asset.allow", "job.approve", "project.init"])
    }

    @Test func staleDocumentIsNoticed() {
        let document = CommandDocument(registry: commandFakes)
        #expect(document.firstDifference(from: document.markdown()) == nil)
        #expect(document.firstDifference(from: document.markdown().replacing("fake.echo", with: "fake.old")) != nil)
        #expect(CommandDocument(registry: CommandRegistry(modules: [ProjectModule.self])).firstDifference(from: document.markdown()) != nil)
    }

    @Test func jsonSchema() throws {
        let s = CommandFake.all.jsonSchema
        #expect(s["type"] == "object" && s["additionalProperties"] == false && s["required"] == nil)
        #expect(s["properties"]?["maxPixel"] == ["type": "integer", "description": "Size", "default": 64, "minimum": 1, "maximum": 128])
        #expect(s["properties"]?["mode"]?["enum"] == ["soft", "hard"])
        for (name, type) in ["tags": "array", "gain": "number", "fast": "boolean", "options": "object", "out": "string", "file": "string"] {
            #expect(s["properties"]?[name]?["type"]?.stringValue == type)
        }
        #expect(commandFakes.command("fake.need")?.input.jsonSchema["required"] == ["value"])
        // Some clients refuse a tool with a list that doesn't say what it holds. A command takes names, and may return anything.
        #expect(s["properties"]?["tags"] == ["type": "array", "items": ["type": "string"], "description": "Tags"])
        #expect(CommandFake.all.resultSchema["properties"]?["tags"]?["items"] == [:])
    }

    /// A person can run help. An agent gets the fields themselves, whichever tools it has.
    @Test func hintsFitTheCaller() async {
        func next(_ name: String, _ caller: Caller) async -> String? { await commandFakes.run(name, input: [:], context: commandContext(caller)).error?.next }
        #expect(await next("fake.need", .cli) == "Run: gametools fake need --help")
        #expect(await next("fake.need", .agent) == "Its fields: value (text, required).")
        #expect(await next("zebra.quux", .cli) == "Run: gametools --help")
        #expect(await next("zebra.quux", .agent) == nil)
    }

    @Test func defaultsAreFilledIn() async {
        let a = await commandFakes.run("fake.echo", input: ["label": "x", "gain": .null, "maxPixel": .number(12)], context: commandContext())
        #expect(a.ok && a.error == nil && a.result == ["label": "x", "maxPixel": 12, "fast": true, "mode": "soft"])
        #expect(await commandFakes.run("fake.echo", input: .null, context: commandContext()).ok)
    }

    @Test(arguments: [
        ("fake.echo", ["lable": "x"], "usage.unknownField"), ("fake.need", [:], "usage.missing"), ("fake.need", ["value": .null], "usage.missing"),
        ("fake.need", ["value": 5], "usage.wrongType"), ("fake.echo", ["maxPixel": 1.5], "usage.wrongType"), ("fake.echo", ["maxPixel": "9"], "usage.wrongType"),
        ("fake.echo", ["maxPixel": 129], "usage.outOfRange"), ("fake.echo", ["gain": -0.1], "usage.outOfRange"), ("fake.echo", ["gain": .number(.infinity)], "usage.wrongType"),
        ("fake.echo", ["fast": "yes"], "usage.wrongType"), ("fake.echo", ["mode": "loud"], "usage.badChoice"), ("fake.echo", ["mode": 1], "usage.wrongType"),
        ("fake.echo", ["tags": "a"], "usage.wrongType"), ("fake.echo", ["options": []], "usage.wrongType"), ("fake.echo", ["source": ""], "usage.wrongType"),
        ("fake.echo", ["file": "/no/such/file"], "usage.fileNotFound"), ("fake.echo", ["out": "a.txt"], "usage.noProject"), ("fake.echo", [1], "usage.notAnObject"),
        ("fake.ecko", [:], "usage.unknownCommand"), ("asset.list", [:], "usage.noProject"),
    ] as [(String, JSONValue, String)])
    func wrongInput(_ name: String, _ input: JSONValue, _ code: String) async {
        let a = await commandFakes.run(name, input: input, context: commandContext())
        #expect(!a.ok && a.error?.code == code && a.exitCode == 64 && a.command == name, "\(String(describing: a.error))")
        #expect(a.error?.message.isEmpty == false)
    }

    /// 2.0 comes back from JSON as 2, so a number field takes both.
    @Test func wholeNumbersFitNumberFields() async throws {
        let sent = try JSONDecoder().decode(JSONValue.self, from: (["gain": .number(2.0)] as JSONValue).data())
        #expect(sent["gain"] == 2)
        for v in [sent, ["gain": 2], ["gain": .number(2.0)]] {
            let a = await commandFakes.run("fake.echo", input: v, context: commandContext())
            #expect(a.ok && a.result["gain"]?.doubleValue == 2)
        }
        #expect(await commandFakes.run("fake.echo", input: ["gain": 3], context: commandContext()).error?.code == "usage.outOfRange")
    }

    @Test func typosGetAHint() async {
        #expect(await commandFakes.run("fake.echo", input: ["lable": "x"], context: commandContext()).error?.next == "Did you mean \"label\"?")
        #expect(await commandFakes.run("fake.ecko", input: [:], context: commandContext()).error?.next == "Did you mean \"fake.echo\"?")
    }

    @Test func strangeErrorsStayInside() async {
        let a = await commandFakes.run("fake.fail", input: [:], context: commandContext())
        #expect(a.error?.code == "command.failed" && a.exitCode == 1)
        let b = await commandFakes.run("fake.nan", input: [:], context: commandContext())
        #expect(try! JSONDecoder().decode(CommandAnswer.self, from: b.json()).error?.code == "internal.badAnswer")
    }

    @Test func approvalTable() async {
        for caller in [Caller.cli, .agent] {
            #expect(await commandFakes.run("fake.play", input: [:], context: commandContext(caller)).error?.code == "approval.required")
            let dry = await commandFakes.run("fake.play", input: [:], context: commandContext(caller, dryRun: true))
            #expect(dry.ok && dry.warnings.count == 1)
        }
        #expect(await commandFakes.run("fake.play", input: [:], context: commandContext(.hand)).ok)
        #expect(await commandFakes.run("job.approve", input: ["job": 1], context: commandContext(.agent)).error?.code == "approval.personOnly")
    }

    @Test func readingStaysInAllowedFolders() async throws {
        let bench = try CommandBench()
        let inside = try bench.write("open/Photo.jpg", "x"), secret = try bench.write("closed/secret.jpg", "x")
        let open = bench.base.appending(path: "open")
        try FileManager.default.createSymbolicLink(at: open.appending(path: "link.jpg"), withDestinationURL: secret)
        try FileManager.default.createSymbolicLink(at: open.appending(path: "up"), withDestinationURL: bench.base)
        func code(_ path: String, _ allow: [URL]?) async -> String? {
            await commandFakes.run("fake.echo", input: ["file": .string(path)], context: commandContext(.agent, allowRead: allow)).error?.code
        }
        #expect(await code(inside.path, [open]) == nil)
        #expect(await code(inside.path.replacing("/open/", with: "/OPEN/"), [open]) == nil)
        #expect(await code(secret.path, nil) == nil)
        for bad in [secret.path, open.path + "/../closed/secret.jpg", open.path + "/link.jpg", open.path + "/up/closed/secret.jpg",
                    secret.path.replacing("/closed/", with: "/CLOSED/"), bench.base.path + "/closed/missing.jpg", bench.base.path + "/open2", "/etc/hosts"] {
            #expect(await code(bad, [open]) == "path.notAllowed", "\(bad)")
        }
        #expect(await code(inside.path, []) == "path.notAllowed")
        #expect(await code(open.path + "/missing.jpg", [open]) == "usage.fileNotFound")
        // The command gets the true path, not the link.
        let a = await commandFakes.run("fake.echo", input: ["file": .string(open.path + "/link.jpg")], context: commandContext())
        #expect(a.result["file"]?.stringValue?.hasSuffix("/closed/secret.jpg") == true)
    }

    @Test func writingStaysInTheProject() throws {
        let bench = try CommandBench()
        _ = try bench.write("Game/Exports/old.txt", "x")
        _ = try bench.write("Game/project.json", "x")
        _ = try bench.write("there", "x")
        let root = bench.project
        try FileManager.default.createSymbolicLink(at: root.appending(path: "away"), withDestinationURL: bench.base)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "dangling"), withDestinationURL: bench.base.appending(path: "nothing"))
        func check(_ path: String) -> Result<String?, CommandError> {
            Result { try commandFakes.prepare("fake.echo", input: ["out": .string(path)], caller: .agent, projectRoot: root, allowRead: [])["out"]?.stringValue }.mapError { $0 as! CommandError }
        }
        #expect(check("Exports/new/a.txt") == .success("Exports/new/a.txt"))
        #expect(check(root.path + "/Exports/a.txt") == .success("Exports/a.txt"))
        for (path, code) in ["Exports/old.txt": "file.exists", "../a.txt": "path.outsideProject", "Exports/../../a": "path.outsideProject", bench.base.path + "/a": "path.outsideProject",
                             "away/a.txt": "path.outsideProject", bench.project.deletingLastPathComponent().path + "/there": "path.outsideProject", "/etc/hosts": "path.outsideProject", "away/there": "path.outsideProject", "dangling": "path.outsideProject", "dangling/a": "path.outsideProject", "Assets/a": "path.reserved", "assets/a": "path.reserved", ".gametools/a": "path.reserved"] {
            guard case .failure(let e) = check(path) else { Issue.record("\(path) was allowed"); continue }
            #expect(e.code == code, "\(path)")
        }
    }
}
