import Foundation
import Synchronization
import Testing
@testable import GTCore

/// A tool with a command on an asset that only a person may run.
private enum PersonFake: ToolModule {
    static let descriptor = ModuleDescriptor(id: "person", name: "Person", symbol: "person", accent: 0, toolVersion: "1")
    static let assetKinds: [AssetKind] = []
    static let commands = [
        Command(name: "person.sign", summary: "Sign it", input: Schema([Field("asset", .asset, "The asset", required: true, position: 0)]),
                effect: .read, personOnly: true) { i, _ in CommandOutput(i) },
        Command(name: "person.wave", summary: "Wave", effect: .read, personOnly: true) { i, _ in CommandOutput(i) },
    ]
}

/// The two ends of a new terminal: what the person has, and what the program has.
private final class PseudoTerminal: Sendable {
    let person: Int32, program: Int32
    init() throws {
        var a: Int32 = 0, b: Int32 = 0
        try #require(openpty(&a, &b, nil, nil, nil) == 0)
        person = a; program = b
    }
    deinit { close(person); close(program) }
    func type(_ text: String) { _ = Data(text.utf8).withUnsafeBytes { write(person, $0.baseAddress, $0.count) } }
    /// What the terminal shows until `text` is there, or until `seconds` are over.
    func shows(_ text: String, _ seconds: Double = 10) async throws -> String {
        var seen = Data()
        let end = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < end, !String(decoding: seen, as: UTF8.self).contains(text) {
            var p = pollfd(fd: person, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, 0) > 0 else { try await Task.sleep(for: .milliseconds(5)); continue }
            var chunk = [UInt8](repeating: 0, count: 4096)
            let n = read(person, &chunk, chunk.count)
            guard n > 0 else { break }
            seen += chunk[0..<n]
        }
        return String(decoding: seen, as: UTF8.self)
    }
}

@Suite(.timeLimit(.minutes(1))) struct TerminalApprovalTests {
    @Test func onlyWhatIsTypedAfterTheQuestionCounts() async throws {
        let terminal = try PseudoTerminal()
        terminal.type("typed too early\n")
        let answer = Task.detached { Terminal.ask("Go on? ", input: terminal.program, output: terminal.program) }
        #expect(try await terminal.shows("Go on? ").contains("Go on? "))
        terminal.type("7\n")
        #expect(await answer.value == "7")
    }

    @Test func bothEndsMustBeATerminal() async throws {
        let terminal = try PseudoTerminal(), input = Pipe(), output = Pipe()
        try input.fileHandleForWriting.write(contentsOf: Data("7\n".utf8))
        let typed = input.fileHandleForReading.fileDescriptor, shown = output.fileHandleForWriting.fileDescriptor
        #expect(Terminal.ask("Go on? ", input: typed, output: shown) == nil)
        #expect(Terminal.ask("Go on? ", input: typed, output: terminal.program) == nil)
        #expect(Terminal.ask("Go on? ", input: terminal.program, output: shown) == nil)
        // Nothing was shown, and nothing was read.
        #expect(try await terminal.shows("Go", 0.1).isEmpty)
        try output.fileHandleForWriting.close(); try input.fileHandleForWriting.close()
        #expect(try output.fileHandleForReading.readToEnd() ?? Data() == Data())
        #expect(try input.fileHandleForReading.readToEnd() == Data("7\n".utf8))
    }

    /// The answer, and the question if one was asked.
    private func run(_ b: CommandBench, _ name: String, _ input: JSONValue = [:], caller: Caller = .cli, dryRun: Bool = false,
                     types: String?, training: String? = nil) async -> (answer: CommandAnswer, asked: String?) {
        let asked = Mutex<String?>(nil)
        let registry = CommandRegistry(modules: [ProjectModule.self, CommandFake.self, PersonFake.self])
        let host = CommandHost(registry: registry, project: b.project, allowRead: nil, workerExecutable: URL(filePath: "/usr/bin/false"), patience: .seconds(20))
        let answer = await OtherTraining.$testAnswer.withValue({ training }) {
            await host.execute(name, input: input, caller: caller, dryRun: dryRun) { q in asked.withLock { $0 = q }; return types }
        }
        return (answer, asked.withLock { $0 })
    }

    @Test func theRightNumberStartsTheJob() async throws {
        let b = try CommandBench()
        #expect(await b.cli("project", "init", b.project.path).code == 0)
        let id = try #require(await run(b, "fake.train", ["name": "x"], caller: .agent, types: nil).answer.job)
        let input: JSONValue = ["job": .int(id)]
        // Trying it out asks nobody and starts nothing. An agent isn't asked either.
        #expect(await run(b, "job.approve", input, dryRun: true, types: "\(id)").asked == nil)
        let agent = await run(b, "job.approve", input, caller: .agent, types: "\(id)")
        #expect(agent.asked == nil && agent.answer.error?.code == "approval.personOnly")
        let wrong = await run(b, "job.approve", input, types: "\(id + 1)")
        #expect(wrong.answer.error?.code == "approval.declined" && wrong.asked?.hasSuffix("Type \(id) to go on: ") == true)
        #expect(await run(b, "job.status", input, types: nil).answer.result["state"] == "waitingForApproval")
        // Another program that trains is named before the person decides.
        let warned = await run(b, "job.approve", input, types: "no", training: "Another program is training.")
        #expect(warned.asked?.hasSuffix("\nAnother program is training.\nType \(id) to go on: ") == true)
        let right = await run(b, "job.approve", input, types: " \(id) ")
        #expect(right.answer.ok && right.answer.result["state"] != "waitingForApproval", "\(String(describing: right.answer.error))")
        #expect(await run(b, "job.approve", ["job": 99], types: "99").answer.error?.code == "job.notFound")
    }

    @Test func anAssetIsApprovedByItsName() async throws {
        let b = try CommandBench()
        #expect(await b.cli("project", "init", b.project.path).code == 0)
        let file = try b.write("in/Hello.note", "hi")
        let made = await run(b, "asset.import", ["file": .string(file.path)], types: nil).answer
        let id = try #require(await run(b, "asset.list", types: nil).answer.result["assets"]?.arrayValue?.first?["id"]?.stringValue, "\(String(describing: made.error))")
        for wrong in [nil, "", "y", "hello", "person.sign"] {
            #expect(await run(b, "person.sign", ["asset": "Hello"], types: wrong).answer.error?.code == (wrong == nil ? "approval.required" : "approval.declined"))
        }
        let right = await run(b, "person.sign", ["asset": "Hello"], types: "Hello")
        #expect(right.asked == "person.sign: Sign it\nHello (note)\nType Hello to go on: ")
        // The command gets the asset that was shown, also when another one has the name by then.
        #expect(right.answer.result["asset"] == .string(id))
        #expect(await run(b, "person.sign", ["asset": "None"], types: "None").answer.error?.code == "asset.notFound")
        // Nothing is named here, so there is nothing to type.
        #expect(await run(b, "person.wave", types: nil).asked == nil)
    }

    /// A new job can't have such a name, but one in a copied project can.
    @Test func aNameCannotChangeWhatTheTerminalShows() async throws {
        let b = try CommandBench()
        #expect(await b.cli("project", "init", b.project.path).code == 0)
        let id = try #require(await run(b, "fake.train", ["name": "x"], caller: .agent, types: nil).answer.job)
        let name = "A\u{1B}[2K\r\nJob 1: nothing\u{202E}"
        for file in ["request.json", "status.json"] {
            let url = b.project.appending(path: ".gametools/jobs/\(id)/\(file)")
            var stored = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            if var request = stored["request"] as? [String: Any] { request["resultName"] = name; stored["request"] = request } else { stored["resultName"] = name }
            try JSONSerialization.data(withJSONObject: stored).write(to: url)
        }
        let asked = try #require(await run(b, "job.approve", ["job": .int(id)], types: "no").asked)
        #expect(asked.contains("Job 1: nothing") && asked.split(separator: "\n").count == 4)
        #expect(!asked.unicodeScalars.contains { "\u{1B}\r\u{202E}".unicodeScalars.contains($0) })
    }
}
