import Foundation
import Synchronization
import Testing
@testable import GTCore

@Suite struct CommandLineTests {
    func parse(_ line: String...) throws -> ParsedLine { try CommandLineParser(registry: commandFakes).parse(line) }
    func input(_ line: String...) throws -> JSONValue? {
        if case .command(_, let i) = try CommandLineParser(registry: commandFakes).parse(line).action { i } else { nil }
    }

    @Test func valuesAndOptions() throws {
        let line = try parse("--project", "P", "fake", "echo", "a.jpg", "--max-pixel", "12", "--gain=0.5", "--fast", "--mode", "hard", "--json", "--options", #"{"a":1}"#, "--dry-run")
        #expect(line.project == "P" && line.json && line.dryRun)
        #expect(line.action == .command(name: "fake.echo", input: ["file": "a.jpg", "maxPixel": 12, "gain": 0.5, "fast": true, "mode": "hard", "options": ["a": 1]]))
        #expect(try input("fake", "echo", "--maxPixel", "12", "--no-fast") == ["maxPixel": 12, "fast": false])
        #expect(try input("fake", "echo", "--gain", "-1", "--label=--odd") == ["gain": -1, "label": "--odd"])
        // A list holds names, and a name may look like a number.
        #expect(try input("fake", "echo", "--tags", "a,007", "--tags", #"["3"]"#) == ["tags": ["a", "007", "3"]])
        #expect(try input("fake", "echo", "--tags", "1.50,1e3,infinity,-0") == ["tags": ["1.50", "1e3", "infinity", "-0"]])
        #expect(try input("fake", "echo", "--tags", #"["a,b"]"#) == ["tags": ["a,b"]])
        #expect(try input("fake", "need", "--", "--json") == ["value": "--json"])
        #expect(try input("fake", "echo", "--maxPixel", "big") == ["maxPixel": "big"])
    }

    @Test func importAsAnotherKind() throws {
        #expect(try parse("asset", "import", "photo.jpg", "--as", "note", "--name", "Brick").action == .command(name: "note.import", input: ["picture": "photo.jpg", "name": "Brick"]))
        #expect(try parse("asset", "import", "--as=note", "photo.jpg").action == .command(name: "note.import", input: ["picture": "photo.jpg"]))
        #expect(try parse("asset", "import", "a.NOTE", "--as", "note").action == .command(name: "asset.import", input: ["file": "a.NOTE", "as": "note"]))
        #expect(try parse("asset", "import", "a.box", "--as", "box").action == .command(name: "asset.import", input: ["file": "a.box", "as": "box"]))
        #expect(try parse("asset", "import", "a.shot", "--as", "note").action == .command(name: "asset.import", input: ["file": "a.shot", "as": "note"]))
        #expect(try parse("export", "--profile", "unity").action == .command(name: "project.export", input: ["profile": "unity"]))
    }

    @Test func builtInWords() throws {
        #expect(try parse("help", "fake", "echo").action == .help(["fake", "echo"]))
        #expect(try parse("fake", "echo", "--help").action == .help(["fake", "echo"]))
        #expect(try parse("docs", "commands").action == .document)
        #expect(try parse("worker", "/tmp/j").action == .worker(folder: "/tmp/j"))
        #expect(try parse("mcp", "--project", "P", "--allow-read", "/a", "--allow-read", "/b", "--modules", "fake,note").action == .mcp(allowRead: ["/a", "/b"], modules: ["fake", "note"]))
    }

    @Test(arguments: [
        ([], "usage.noCommand"), (["fak", "echo"], "usage.unknownCommand"), (["fake"], "usage.noVerb"), (["fake", "eco"], "usage.unknownCommand"),
        (["fake", "echo", "a", "b"], "usage.tooMany"), (["fake", "echo", "--what", "1"], "usage.unknownField"), (["fake", "echo", "--label"], "usage.missingValue"),
        (["fake", "echo", "--label", "a", "--label", "b"], "usage.repeated"), (["fake", "echo", "--max-pixel", "big"], "usage.wrongType"), (["fake", "need"], "usage.missing"),
        (["fake", "echo", "--mode", "x"], "usage.badChoice"), (["asset", "list", "--project"], "usage.missingValue"), (["docs"], "usage.unknownCommand"),
        (["worker"], "usage.missing"), (["mcp", "--what", "x"], "usage.unknownField"), (["mcp", "--modules", "nope"], "usage.badChoice"), (["mcp"], "usage.noProject"), (["mcp", "--project", "/", "--modules", "fake,nope"], "usage.badChoice"), (["mcp", "--modules", ","], "usage.missingValue"),
        (["mcp", "--dry-run"], "usage.unknownField"), (["mcp", "--dry-run", "--project", "/"], "usage.unknownField"), (["--dry-run", "worker", "/tmp/j"], "usage.unknownField"),
        (["mcp", "--project", "/no/such/folder"], "usage.noProject"), (["mcp", "--project", "/"], "usage.noProject"),
        (["version", "x"], "usage.tooMany"), (["nope", "--help"], "usage.unknownCommand"), (["asset", "list"], "usage.noProject"),
    ] as [([String], String)])
    func wrongUsageExitsWith64(_ line: [String], _ code: String) async throws {
        let bench = try CommandBench()
        let tool = { (args: [String]) async -> (Int32, Data, Data) in
            let hooks = CommandLineTool.Hooks(out: { d in bench.out.withLock { $0 += d } }, err: { d in bench.err.withLock { $0 += d } }, ask: { _ in nil }, worker: { _, _ in 0 }, mcp: { _, _, _ in 0 })
            let exit = await CommandLineTool(registry: commandFakes, executable: URL(filePath: "/usr/bin/false"), folder: bench.base, environment: [:], hooks: hooks).run(args)
            return (exit, bench.out.withLock { let d = $0; $0 = Data(); return d }, bench.err.withLock { let d = $0; $0 = Data(); return d })
        }
        let (exit, out, err) = await tool(line)
        #expect(exit == 64 && out.isEmpty && String(decoding: err, as: UTF8.self).hasPrefix("error: "))
        let (exit2, out2, err2) = await tool(["--json"] + line)
        #expect(exit2 == 64 && err2.isEmpty)
        #expect(try JSONDecoder().decode(CommandAnswer.self, from: out2).error?.code == code)
    }

    @Test func otherExitCodesAndOutput() async throws {
        let bench = try CommandBench()
        #expect(await bench.cli("fake", "need", "x").code == 0)
        let failed = await bench.cli("fake", "fail")
        #expect(failed.code == 1 && failed.out.isEmpty)
        let json = await bench.cli("fake", "need", "x", "--json")
        #expect(json.err.isEmpty && json.out.filter { $0 == "\n" }.count == 1)
        #expect(try JSONDecoder().decode(CommandAnswer.self, from: Data(json.out.utf8)).result == ["value": "x"])
        let version = await bench.cli("version")
        #expect(version.code == 0 && version.out.contains("Fake Tool 9.9 (Apache-2.0)\n  Only for tests."))
        #expect(try JSONDecoder().decode(CommandAnswer.self, from: Data(await bench.cli("version", "--json").out.utf8)).result["modules"]?.arrayValue?.count == 3)
        #expect(await bench.cli("docs", "commands").out == CommandDocument(registry: commandFakes).markdown())
        #expect(await bench.cli("--help").out.contains("asset list"))
        #expect(await bench.cli("worker", "x").code == 7)
    }

    /// A client shows a server that stops at the start. A wrong folder would only make each command fail later.
    @Test func theServerNeedsARealProject() async throws {
        let bench = try CommandBench(), served = Mutex<String?>(nil)
        for name in ["Game", "Other", "Empty"] { try FileManager.default.createDirectory(at: bench.base.appending(path: "\(name)/Deep"), withIntermediateDirectories: true) }
        for name in ["Game", "Other"] { _ = try bench.write("\(name)/project.json", "{}") }
        func start(_ arguments: [String], in folder: String, named: String? = nil) async -> (code: Int32, project: String?, err: String) {
            served.withLock { $0 = nil }
            bench.err.withLock { $0 = Data() }
            let hooks = CommandLineTool.Hooks(out: { _ in }, err: { d in bench.err.withLock { $0 += d } }, ask: { _ in nil }, worker: { _, _ in 0 }, mcp: { host, _, _ in
                served.withLock { $0 = host.project?.lastPathComponent }
                return 8
            })
            let code = await CommandLineTool(registry: commandFakes, executable: URL(filePath: "/usr/bin/false"), folder: bench.base.appending(path: folder),
                                             environment: named.map { ["CLAUDE_PROJECT_DIR": $0] } ?? [:], hooks: hooks).run(["mcp"] + arguments)
            return (code, served.withLock { $0 }, String(decoding: bench.err.withLock { $0 }, as: UTF8.self))
        }
        let base = bench.base.path
        #expect(await start(["--project", base + "/Game"], in: "Empty", named: base + "/Other").project == "Game")
        #expect(await start([], in: "Empty", named: base + "/Other").project == "Other")
        #expect(await start([], in: "Game/Deep").project == "Game")
        // The variable names the folder of the client's work, which need not be a project.
        for named in ["", base + "/Empty", base + "/nowhere"] { #expect(await start([], in: "Game/Deep", named: named).project == "Game", "\(named)") }

        let wrong = await start(["--project", base + "/Empty"], in: "Game")
        #expect(wrong.code == 64 && wrong.project == nil && wrong.err.contains("\(base)/Empty") && wrong.err.contains("Pass --project"), "\(wrong.err)")
        let none = await start([], in: "Empty", named: base + "/nowhere")
        #expect(none.code == 64 && none.project == nil && none.err.contains("\(base)/nowhere (CLAUDE_PROJECT_DIR)") && none.err.contains("\(base)/Empty"), "\(none.err)")
    }

    @Test func helpExplainsTheServer() throws {
        let page = try HelpText(registry: commandFakes).page(["mcp"])
        for word in ["--project", "--allow-read", "--modules", "CLAUDE_PROJECT_DIR", "docs/CONNECT.md", "dryRun", "job approve", "fake, note"] { #expect(page.contains(word), "\(word)") }
        #expect(try parse("mcp", "--project", "x", "--help").action == .help(["mcp"]))
        #expect(!page.contains("fake, note, project"))
    }

    /// A name comes from a project file. It must not colour the terminal, clear a line or pass for a line of its own.
    @Test func namesCannotSteerTheTerminal() {
        let name = "Wall\u{1B}[2K\u{1B}[31m\nerror: gone\u{202E}\u{7}\u{9B}\u{2028}x"
        let list = HumanText(CommandAnswer(command: "asset.list", output: CommandOutput(["assets": [["name": .string(name), "kind": "note"]]],
                                                                                       outputs: [OutputFile(path: name, size: 1, sha256: "")], warnings: [name])))
        let one = HumanText(CommandAnswer(command: "asset.inspect", output: CommandOutput(["name": .string(name), "made": ["name": .string(name)], "tags": [.string(name)]])))
        let failed = HumanText(CommandAnswer(command: "x", error: CommandError("x.y", name, next: name, log: name)))
        for text in [list.out, list.err, one.out, one.err, failed.out, failed.err] {
            #expect(!text.unicodeScalars.contains { $0 != "\n" && [.control, .format, .lineSeparator].contains($0.properties.generalCategory) }, "\(text.debugDescription)")
            #expect(!text.split(separator: "\n").contains { $0.hasPrefix("error: gone") }, "\(text.debugDescription)")
        }
        #expect(list.out.hasPrefix("assets:\n  Wall\u{FFFD}[2K\u{FFFD}[31m\u{FFFD}error: gone"), "\(list.out.debugDescription)")
        // Joiners belong to names in some scripts and to emoji.
        #expect(HumanText(CommandAnswer(command: "x", output: CommandOutput(["name": "می\u{200C}خواهم 👩\u{200D}🎨\tÉ"]))).out == "name: می\u{200C}خواهم 👩\u{200D}🎨 É\n")
    }

    @Test(.timeLimit(.minutes(1))) func outputThatFailsIsAnError() async throws {
        #expect(throws: POSIXError(.EBADF)) { try ProgramOutput.write(Data("x".utf8), to: -1) }
        let pipe = Pipe(), fd = pipe.fileHandleForWriting.fileDescriptor
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        // A program that another test starts now must not keep the pipe open.
        for end in [fd, pipe.fileHandleForReading.fileDescriptor] { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        // A full pipe that does not block: the rest waits until the reader takes some.
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let long = Data(repeating: 65, count: 1_000_000)
        let reading = Task.detached {
            try await Task.sleep(for: .milliseconds(100))
            var count = 0
            // `read` waits until it has all that it was asked for, so the last piece must not ask for more than there is.
            while count < long.count, let more = try pipe.fileHandleForReading.read(upToCount: min(65_536, long.count - count)) { count += more.count }
            return count
        }
        try ProgramOutput.write(long, to: fd)
        #expect(try await reading.value == long.count)
        try pipe.fileHandleForReading.close()
        #expect(throws: POSIXError(.EPIPE)) { try ProgramOutput.write(Data("x".utf8), to: fd) }
    }
}
