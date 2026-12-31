import Foundation
import ImageIO
import Synchronization
import Testing
@testable import GTCore

@Suite struct CommandProjectTests {
    func bench() async throws -> CommandBench {
        let b = try CommandBench()
        let r = await b.cli("project", "init", b.project.path)
        try #require(r.code == 0, "\(r.err)")
        return b
    }
    func answer(_ b: CommandBench, _ name: String, _ input: JSONValue = [:], caller: Caller = .cli, dryRun: Bool = false) async -> CommandAnswer {
        await b.host().execute(name, input: input, caller: caller, dryRun: dryRun)
    }

    @Test func wholeRound() async throws {
        let b = try await bench()
        #expect(await b.cli("project", "init", b.project.path).code == 1)
        let file = try b.write("in/Hello.note", "hi")

        let dry = await answer(b, "asset.import", ["file": .string(file.path)], dryRun: true)
        #expect(dry.ok && dry.result["name"] == "Hello")
        #expect(await answer(b, "asset.list").result["assets"] == [])

        let made = await answer(b, "asset.import", ["file": .string(file.path)])
        #expect(made.ok && made.result["kind"] == "note" && made.result["tool"] == "fake" && made.result["state"] == "current", "\(String(describing: made.error))")
        #expect(try made.outputs.first?.sha256 == FileHash.sha256(of: file) && made.outputs.first?.size == 2)
        #expect(await answer(b, "asset.import", ["file": .string(file.path)]).error?.code == "asset.exists")

        let seen = await answer(b, "asset.inspect", ["asset": "Hello"])
        #expect(seen.result["facts"] == ["text": "hi"] && seen.result["origin"]?["command"] == "asset.import")

        let picture = await answer(b, "asset.preview", ["asset": "Hello"])
        let png = try #require(picture.result["path"]?.stringValue)
        let source = try #require(CGImageSourceCreateWithURL(URL(filePath: png) as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 1024 && image.height == 478 && picture.result["width"] == 1024)
        #expect(FileManager.default.fileExists(atPath: b.project.appending(path: picture.outputs[0].path).path))

        #expect(await answer(b, "asset.rename", ["asset": "Hello", "name": "Bye"]).result["name"] == "Bye")
        #expect(await answer(b, "project.undo", caller: .hand).result["step"]?.stringValue?.isEmpty == false)
        #expect(await answer(b, "asset.inspect", ["asset": "Hello"]).ok)
        #expect(await answer(b, "project.redo", caller: .hand).ok)
        #expect(await answer(b, "project.redo", caller: .hand).error?.code == "project.nothingToRedo")

        for caller in [Caller.cli, .agent] { #expect(await answer(b, "asset.remove", ["asset": "Bye"], caller: caller).error?.code == "approval.required") }
        #expect(await answer(b, "asset.remove", ["asset": "Bye"], caller: .agent, dryRun: true).ok)
        let path = try #require(made.outputs.first?.path)
        let listed = await answer(b, "asset.list", ["kind": "note"]).result["assets"]?.arrayValue
        #expect(listed?.count == 1)
        let now = b.project.appending(path: listed?.first?["path"]?.stringValue ?? path)
        try Data("changed".utf8).write(to: now)
        let info = await answer(b, "project.info")
        #expect(info.result["assets"] == 1 && info.result["attention"]?.arrayValue?.first?["state"] == "changedOutside")
        #expect(await answer(b, "asset.accept", ["asset": "Bye"]).result["state"] == "current")
        #expect(await answer(b, "asset.remove", ["asset": "Bye"], caller: .hand).ok)
        #expect(await answer(b, "asset.list").result["assets"] == [])
    }

    /// The host gives the tools' kinds to the project it opens.
    @Test func aRecordInASourceIsNoChange() async throws {
        let b = try await bench(), kind = CommandFake.assetKinds[0]
        let store = try await ProjectStore.open(at: b.project)
        func file(_ text: String) async throws -> URL {
            let url = try await store.stagingFolder().appending(path: "x.note")
            try Data(text.utf8).write(to: url)
            return url
        }
        let from = try await store.add(staged: file("a"), name: "From", kind: "note", tool: "fake", origin: nil, caller: .hand)
        let source = AssetSource(asset: from.id, sha256: from.sha256, role: "note", content: try kind.contentHash(of: store.url(of: from)))
        _ = try await store.add(staged: file("made"), name: "Made", kind: "note", tool: "fake", origin: Origin(command: "fake.make", settings: [:], sources: [source]), caller: .hand)
        _ = try await store.replace(from.id, staged: file("ahistory of runs"), origin: nil, caller: .hand)
        await store.close()
        #expect(await answer(b, "asset.inspect", ["asset": "Made"]).result["state"] == "current")

        let again = try await ProjectStore.open(at: b.project)
        let next = try await again.stagingFolder().appending(path: "x.note")
        try Data("b".utf8).write(to: next)
        _ = try await again.replace(from.id, staged: next, origin: nil, caller: .hand)
        await again.close()
        #expect(await answer(b, "asset.inspect", ["asset": "Made"]).result["state"] == "outOfDate")
    }

    /// Everyone may take back their own last step, also with the app closed. Someone else's needs a person.
    @Test(arguments: [Caller.hand, .cli, .agent]) func onlyYourOwnStepIsUndoneWithoutAPerson(_ maker: Caller) async throws {
        let b = try await bench(), file = try b.write("in/Hello.note", "hi"), all = [Caller.hand, .cli, .agent]
        func count() async -> Int? { await answer(b, "asset.list").result["assets"]?.arrayValue?.count }
        #expect(await answer(b, "project.undo", caller: maker, dryRun: true).error?.code == "project.nothingToUndo")
        #expect(await answer(b, "asset.import", ["file": .string(file.path)], caller: maker).ok)
        // A step's name says who made it.
        let name: JSONValue = switch maker { case .hand: "Add Hello"; case .cli: "Add Hello (command line)"; case .agent: "Add Hello (agent)" }
        for (command, before, after) in [("project.undo", 1, 0), ("project.redo", 0, 1)] {
            for caller in all where caller != .hand && caller != maker {
                let refused = await answer(b, command, caller: caller)
                #expect(refused.error?.code == "approval.required" && refused.error?.message.contains("Add Hello") == true, "\(caller)")
                #expect(await count() == before)
            }
            for caller in all {
                let dry = await answer(b, command, caller: caller, dryRun: true)
                #expect(dry.ok && dry.result["step"] == name, "\(caller): \(dry.result)")
                #expect(dry.warnings.contains { $0.contains("needs a person's approval") } == (caller != .hand && caller != maker), "\(caller)")
            }
            #expect(await answer(b, command, caller: maker).result["step"] == name)
            #expect(await count() == after)
        }
        #expect(await answer(b, "project.redo", caller: maker).error?.code == "project.nothingToRedo")
        // A person may undo anyone's step.
        #expect(await answer(b, "project.undo", caller: .hand).ok)
    }

    @Test func importsACapture() async throws {
        let b = try await bench()
        let shot = try b.write("in/Take.shot/text", "hi").deletingLastPathComponent()
        func files() throws -> [String] { try FileManager.default.subpathsOfDirectory(atPath: b.project.path).filter { $0.hasPrefix("Assets/") || $0.hasPrefix(".gametools/staging/") } }

        let dry = await answer(b, "asset.import", ["file": .string(shot.path)], dryRun: true)
        #expect(dry.ok && dry.result["name"] == "Take" && dry.result["kind"] == "note" && dry.warnings.count == 1)
        #expect(try files() == [])

        // The command line keeps this one here too, although notes have an import of their own.
        let made = await answer(b, "asset.import", ["file": .string(shot.path), "as": "note"])
        #expect(made.ok && made.result["kind"] == "note" && made.result["tool"] == "fake" && made.warnings == ["The rest stays in Take.shot."], "\(String(describing: made.error))")
        #expect(try files() == ["Assets/Take.note"])
        let seen = await answer(b, "asset.inspect", ["asset": "Take"]).result
        #expect(seen["facts"] == ["text": "hi"] && seen["origin"]?["command"] == "asset.import")
        #expect(seen["origin"]?["settings"] == ["file": "Take.shot", "capture": "id-1", "frames": 3])
        #expect(await answer(b, "asset.import", ["file": .string(shot.path)]).error?.code == "asset.exists")

        #expect(await answer(b, "project.undo", caller: .hand).ok)
        #expect(await answer(b, "asset.list").result["assets"] == [])
        #expect(try files() == [])
    }

    @Test func captureRefusals() async throws {
        let b = try await bench()
        func failure(_ path: String, _ text: String, _ more: [String: JSONValue] = [:], folder: Bool = true) async throws -> CommandError? {
            let url = try b.write(folder ? path + "/text" : path, text)
            return await answer(b, "asset.import", .object(more.merging(["file": .string(folder ? url.deletingLastPathComponent().path : url.path)]) { a, _ in a })).error
        }
        let damaged = try await failure("in/Damaged.shot", "damaged")
        #expect(damaged?.code == "asset.badCapture" && damaged?.message == "Damaged.shot cannot be used: Hash mismatch." && damaged?.next?.isEmpty == false)
        // The tool's own check of the finished asset.
        #expect(try await failure("in/Broken.shot", "broken")?.code == "fake.broken")
        #expect(try await failure("in/File.shot", "x", folder: false)?.code == "asset.wrongKind")
        #expect(try await failure("in/Box.shot", "x", ["as": "box"])?.code == "asset.wrongKind")
        let linked = try b.write("in/Linked.shot/text", "x").deletingLastPathComponent()
        try FileManager.default.createSymbolicLink(at: linked.appending(path: "link"), withDestinationURL: URL(filePath: "/etc/hosts"))
        #expect(await answer(b, "asset.import", ["file": .string(linked.path)]).error?.code == "asset.hasLinks")
        #expect(await answer(b, "asset.list").result["assets"] == [])
        let left = try FileManager.default.subpathsOfDirectory(atPath: b.project.path).filter { $0.hasPrefix("Assets/") || $0.hasPrefix(".gametools/staging/") }
        #expect(left == [])
    }

    @Test func importRefusals() async throws {
        let b = try await bench()
        let box = try b.write("in/A.box/x", "1").deletingLastPathComponent()
        #expect(await answer(b, "asset.import", ["file": .string(box.path)]).ok)
        try FileManager.default.createSymbolicLink(at: box.appending(path: "link"), withDestinationURL: URL(filePath: "/etc/hosts"))
        #expect(await answer(b, "asset.import", ["file": .string(box.path), "name": "B"]).error?.code == "asset.hasLinks")
        func code(_ path: String, _ text: String, _ more: [String: JSONValue] = [:]) async throws -> String? {
            let url = try b.write(path, text)
            return await answer(b, "asset.import", .object(more.merging(["file": .string(url.path)]) { a, _ in a })).error?.code
        }
        #expect(try await code("in/a.jpg", "x") == "asset.unknownKind")
        #expect(try await code("in/b.jpg", "x", ["as": "note"]) == "asset.wrongKind")
        #expect(try await code("in/c.box", "x") == "asset.wrongKind")
        #expect(try await code("in/d.note", "broken") == "fake.broken")
        #expect(try await code("in/e.note", "x", ["name": " "]) == "usage.badName")
        #expect(await answer(b, "asset.list").result["assets"]?.arrayValue?.count == 1)
    }

    @Test func export() async throws {
        let b = try await bench()
        let file = try b.write("in/Hello.note", "hi")
        #expect(await answer(b, "asset.import", ["file": .string(file.path)]).ok)
        _ = try b.write("Game/Profiles/mine.json", #"{"name":"mine","upAxis":"z","units":"cm","normalY":"-y","formats":{"note":["txt","source"]},"layout":"{kind}/{name}"}"#)
        #expect(await answer(b, "project.export", ["profile": "mine"], dryRun: true).outputs.isEmpty)
        let done = await answer(b, "project.export", ["profile": "mine"])
        #expect(done.ok && done.warnings == ["up is z"], "\(String(describing: done.error))")
        #expect(Set(done.outputs.map(\.path)) == Set(["Hello.txt", "Hello.note", "origin.json"].map { "Exports/mine/Export/note/Hello/\($0)" }))
        let note = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: b.project.appending(path: "Exports/mine/Export/note/Hello/origin.json")))
        #expect(note["tool"]?["version"] == "9.9" && note["tool"]?["license"] == "Apache-2.0" && note["commercialUse"] == "yes" && note["sources"]?.arrayValue?.count == 1)
        #expect(await answer(b, "project.export", ["profile": "mine"]).error?.code == "export.exists")
        #expect(await answer(b, "project.export", ["profile": "mine", "name": "Two", "assets": ["Hello"]]).ok)

        #expect(await answer(b, "project.export", ["profile": "none"]).error?.code == "profile.notFound")
        #expect(await answer(b, "project.export", ["profile": "../x"]).error?.code == "usage.badChoice")
        #expect(await answer(b, "project.export").error?.code == "usage.missing")
        func tried(_ formats: String, _ layout: String = "{name}") async throws -> String? {
            let url = try b.write("p.json", #"{"name":"p","upAxis":"y","units":"m","normalY":"+y","formats":\#(formats),"layout":"\#(layout)"}"#)
            return await answer(b, "project.export", ["profileFile": .string(url.path)]).error?.code
        }
        #expect(try await tried(#"{"note":["fbx"]}"#) == "export.noFormat")
        #expect(try await tried(#"{"box":["source"]}"#) == "export.nothing")
        #expect(try await tried(#"{"note":["source"]}"#, "../{name}") == "profile.invalid")
        #expect(try await tried(#"{"note":["source"]}"#, "all") == "profile.invalid")
        #expect(try await tried("1") == "profile.invalid")
    }

    @Test func agentsCannotApprove() async throws {
        let b = try await bench()
        let job = await answer(b, "fake.train", ["name": "x"], caller: .agent)
        let id = try #require(job.job, "\(String(describing: job.error))")
        #expect(job.result["state"] == "waitingForApproval")
        let input: JSONValue = ["job": .int(id)]
        #expect(await answer(b, "job.approve", input, caller: .agent).error?.code == "approval.personOnly")
        let noTerminal = await b.cli("job", "approve", "\(id)", "--project", b.project.path, "--json")
        #expect(noTerminal.code == 1 && noTerminal.out.contains("approval.required") && noTerminal.out.contains("Open the project in Game Tools"))
        #expect(noTerminal.err.contains("fake.train, makes T") && noTerminal.err.contains("1.5 minutes") && noTerminal.err.contains("1 MB"))
        for typed in ["yes", "approve", "", "\(id)0"] {
            #expect(await b.cli("job", "approve", "\(id)", "--project", b.project.path, typed: typed).err.contains("Not approved"))
        }
        #expect(await answer(b, "job.status", input).result["state"] == "waitingForApproval")
        #expect(await answer(b, "job.list", ["active": true]).result["jobs"]?.arrayValue?.count == 1)
        #expect(await answer(b, "job.result", input).error?.code == "job.notFinished")
        #expect(await answer(b, "job.cancel", input, dryRun: true).ok)
        #expect(await answer(b, "job.cancel", input).result["state"] == "canceled")
        #expect(await answer(b, "job.result", input).ok == false)
        #expect(await answer(b, "job.status", ["job": 99]).error?.code == "job.notFound")
    }

    /// The CLI makes projects without a terminal. An agent never does, not even in a folder it may read.
    @Test func onlyPeopleMakeProjects() async throws {
        let b = try CommandBench()
        let made = await b.host(allowRead: [b.base]).execute("project.init", input: ["folder": .string(b.project.path)], caller: .agent)
        #expect(made.error?.code == "approval.personOnly" && !FileManager.default.fileExists(atPath: b.project.path))
        let tools = MCPServer(registry: commandFakes, execute: { n, _ in CommandAnswer(command: n, output: CommandOutput()) }).toolList()
        #expect(!tools.contains { $0["name"] == "project_init" })
        #expect(await b.cli("project", "init", b.project.path, typed: nil).code == 0)
    }

    /// Both commands land, one after the other.
    @Test func commandsWaitForEachOther() async throws {
        let b = try await bench()
        let files = try (0..<6).map { try b.write("in/n\($0).note", "\($0)") }
        let answers = await withTaskGroup(of: CommandAnswer.self) { group in
            for f in files { group.addTask { await b.host().execute("asset.import", input: ["file": .string(f.path)], caller: .cli) } }
            return await group.reduce(into: []) { $0.append($1) }
        }
        let errors = answers.compactMap(\.error)
        #expect(errors == [])
        #expect(await answer(b, "asset.list").result["assets"]?.arrayValue?.count == 6)
    }

    /// Every call of an agent goes through one host. While a long write is at work, questions are answered, and other writes wait their turn.
    @Test func questionsDoNotWaitForALongWrite() async throws {
        let b = try await bench(), host = b.host(with: slowFakes)
        let gate = SlowFake.Gate(), id = SlowFake.gates.withLock { $0.append(gate); return $0.count - 1 }
        async let long = host.execute("slow.work", input: ["gate": .int(id)], caller: .agent)
        for _ in 0..<500 where !gate.began.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(gate.began.withLock { $0 })

        let start = ContinuousClock.now
        for name in ["job.list", "asset.list", "project.info"] { #expect(await host.execute(name, input: [:], caller: .agent).ok, "\(name)") }
        #expect(await host.execute("job.status", input: ["job": 1], caller: .agent).error?.code == "job.notFound")
        #expect(await host.execute("slow.work", input: ["gate": .int(id)], caller: .agent, dryRun: true).ok)
        #expect(ContinuousClock.now - start < .seconds(5))
        // Another process, which can't share, is told so.
        #expect(await b.host(patience: .milliseconds(200)).execute("job.list", input: [:], caller: .cli).error?.code == "project.locked")

        let file = try b.write("in/Hello.note", "hi")
        async let second = host.execute("asset.import", input: ["file": .string(file.path)], caller: .agent)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await host.execute("asset.list", input: [:], caller: .agent).result["assets"] == [])
        gate.open.withLock { $0 = true }
        #expect(await long.ok)
        #expect(await second.ok)
        #expect(await host.execute("asset.list", input: [:], caller: .agent).result["assets"]?.arrayValue?.count == 1)
        // Nobody uses it now, so it is closed.
        await (try ProjectStore.open(at: b.project)).close()
    }

    @Test func aWriteThatWaitsTooLongDoesNothing() async throws {
        let b = try await bench(), host = b.host(with: slowFakes, patience: .milliseconds(300))
        let gate = SlowFake.Gate(), id = SlowFake.gates.withLock { $0.append(gate); return $0.count - 1 }
        async let long = host.execute("slow.work", input: ["gate": .int(id)], caller: .agent)
        for _ in 0..<500 where !gate.began.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        let file = try b.write("in/Hello.note", "hi")
        #expect(await host.execute("asset.import", input: ["file": .string(file.path)], caller: .agent).error?.code == "project.busy")
        // One that was canceled while it waited gives its place back.
        let canceled = Task { await host.execute("project.export", input: ["profile": "generic"], caller: .agent) }
        try await Task.sleep(for: .milliseconds(100))
        canceled.cancel()
        #expect(await canceled.value.error?.code == "command.canceled")
        gate.open.withLock { $0 = true }
        #expect(await long.ok)
        #expect(await host.execute("asset.list", input: [:], caller: .agent).result["assets"] == [])
        #expect(await host.execute("asset.import", input: ["file": .string(file.path)], caller: .agent).ok)
    }

    /// Many calls at the same moment, as agents send them. None may find the project locked by its own server, however little it waits.
    @Test func manyCallsAtOnceShareTheProject() async throws {
        let b = try await bench(), file = try b.write("in/Hello.note", "hi")
        let setup = b.host(), host = b.host(patience: .zero)
        #expect(await setup.execute("asset.import", input: ["file": .string(file.path)], caller: .cli).ok)
        for round in 0..<20 {
            let errors = await withTaskGroup(of: CommandError?.self) { group in
                for i in 0..<30 {
                    group.addTask {
                        await (i % 2 == 0 ? host.execute("job.list", input: [:], caller: .agent) : host.execute("asset.preview", input: ["asset": "Hello", "maxPixel": 64], caller: .agent)).error
                    }
                }
                return await group.reduce(into: []) { if let e = $1 { $0.append(e) } }
            }
            #expect(errors.isEmpty, "round \(round): \(errors.prefix(3))")
        }
        await (try ProjectStore.open(at: b.project)).close()
    }

    /// With the project open elsewhere, the owner runs the command. With nobody answering, it gives up.
    @Test func lockedProjectGoesToItsOwner() async throws {
        let b = try await bench()
        let store = try await ProjectStore.open(at: b.project)
        #expect(await b.host(patience: .milliseconds(200)).execute("asset.list", input: [:], caller: .cli).error?.code == "project.locked")
        let server = try OwnerServer(project: b.project) { request in
            await commandFakes.run(request.command, input: request.input, context: CommandContext(caller: request.caller, project: store, jobs: nil, dryRun: request.dryRun))
        }
        let file = try b.write("in/Far.note", "hi")
        let made = await b.host().execute("asset.import", input: ["file": .string(file.path)], caller: .cli)
        #expect(made.ok && made.result["name"] == "Far", "\(String(describing: made.error))")
        #expect(await store.assets().map(\.name) == ["Far"])
        server.stop()
        await store.close()
    }
}

/// A tool with a write that takes until the test says so.
private enum SlowFake: ToolModule {
    final class Gate: Sendable { let began = Mutex(false), open = Mutex(false) }
    static let gates = Mutex<[Gate]>([])
    static let descriptor = ModuleDescriptor(id: "slow", name: "Slow", symbol: "star", accent: 0, toolVersion: "1")
    static let assetKinds: [AssetKind] = []
    static let commands = [Command(name: "slow.work", summary: "Work", input: Schema([Field("gate", .int, "Which gate", required: true)]), effect: .write) { input, context in
        guard !context.dryRun else { return CommandOutput() }
        let gate = gates.withLock { $0[input["gate"]!.intValue!] }
        gate.began.withLock { $0 = true }
        for _ in 0..<3000 where !gate.open.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        return CommandOutput()
    }]
}
private let slowFakes = CommandRegistry(modules: [ProjectModule.self, CommandFake.self, SlowFake.self])
