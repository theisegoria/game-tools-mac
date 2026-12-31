import Foundation
import Testing
@testable import GTCore

/// The helper's dummy runner behind commands, and one that makes an asset at once.
private enum RebuildFake: ToolModule {
    static let descriptor = ModuleDescriptor(id: "dummy", name: "Dummy", symbol: "star", accent: 0, toolVersion: "1")
    static let assetKinds = [AssetKind(id: "dummy", fileExtension: "dummy", isFolder: false, inspect: { _ in [:] })]
    static func job(_ name: String, _ lane: Lane) -> Command {
        Command(name: name, summary: "Run", input: Schema([Field("material", .asset, "From", required: true), Field("name", .string, "Name"), Field("seconds", .number, "How long"), Field("resume", .int, "Job")]),
                effect: .job(lane)) { input, context in
            let project = try context.requireProject(), from = try await project.asset(input["material"]?.stringValue, kinds: ["dummy"]).asset
            let name = input["name"]?.stringValue ?? from.name
            guard await !project.isTaken(name, kind: "dummy") else { throw CommandError("asset.exists", "Taken.") }
            guard !context.dryRun else { return CommandOutput(["timeLimit": 30, "diskEstimate": 1000]) }
            let job = try await context.requireJobs().enqueue(JobRequest(command: "dummy.run", input: input, lane: lane, caller: context.caller,
                sources: [AssetSource(asset: from.id, sha256: from.sha256, role: "material")], timeLimit: 30, diskEstimate: 1000, resultName: name, resultKind: "dummy", tool: "dummy"))
            return CommandOutput(job: job.id)
        }
    }
    static let commands = [
        // `dummy.run` is what the helper can run, so that is what the origins say.
        job("dummy.run", .cpu), job("dummy.train", .gpu),
        Command(name: "dummy.make", summary: "Make", input: Schema([Field("text", .string, "Text", required: true), Field("name", .string, "Name")]), effect: .write) { input, context in
            let project = try context.requireProject(), file = try await project.stagingFolder().appending(path: "x.dummy")
            try Data((input["text"]?.stringValue ?? "").utf8).write(to: file)
            let made = try await project.add(staged: file, name: input["name"]?.stringValue ?? "x", kind: "dummy", tool: "dummy", origin: Origin(command: "dummy.make", settings: input), caller: context.caller)
            return CommandOutput(["id": .string(made.id)])
        },
        Command(name: "dummy.wipe", summary: "Remove everything", effect: .write) { _, context in
            for asset in try await context.requireProject().assets() { try await context.requireProject().remove(asset.id, caller: context.caller) }
            return CommandOutput()
        },
    ]
}

/// One at a time: the other job tests watch runs of a second, and miss them when too many workers start at once.
@Suite(.serialized, .timeLimit(.minutes(2))) struct RebuildTests {
    final class Bench: Sendable {
        let jobs: JobBench, store: ProjectStore, center: JobCenter
        let registry = CommandRegistry(modules: [ProjectModule.self, RebuildFake.self])
        init() async throws {
            jobs = try await JobBench()
            store = try await ProjectStore.create(at: jobs.root, kinds: RebuildFake.assetKinds, environment: jobs.environment)
            center = jobs.center
        }
        func run(_ name: String, _ input: JSONValue = [:], _ caller: Caller = .hand, dryRun: Bool = false) async -> CommandAnswer {
            await registry.run(name, input: input, context: CommandContext(caller: caller, project: store, jobs: center, dryRun: dryRun))
        }
        func stage(_ text: String) async throws -> URL {
            let url = try await store.stagingFolder().appending(path: "x.dummy")
            try Data(text.utf8).write(to: url)
            return url
        }
        func text(_ id: String) async throws -> String { try String(contentsOf: store.url(of: try await store.asset(id)), encoding: .utf8) }
        func state(_ id: String) async throws -> AssetState { try await store.state(of: try await store.asset(id)) }
        /// Made from `source`, as the helper makes it.
        func add(_ name: String, from source: Asset? = nil, _ command: String = "dummy.run", text: String = "", settings: JSONValue? = nil) async throws -> Asset {
            try await store.add(staged: stage(text), name: name, kind: "dummy", tool: "dummy", origin: source.map {
                Origin(command: command, settings: settings ?? ["material": .string($0.id), "name": .string(name)], sources: [AssetSource(asset: $0.id, sha256: $0.sha256, role: "material")])
            }, caller: .hand)
        }
        /// First, Second from it and Third from that. Then the first one changes.
        func chain(second command: String = "dummy.run") async throws -> [Asset] {
            let a = try await add("First", text: "clay"), b = try await add("Second", from: a, command, text: "clay used"), c = try await add("Third", from: b, text: "clay used used")
            _ = try await store.replace(a.id, staged: stage("mud"), origin: nil, caller: .hand)
            return [a, b, c]
        }
        func outdated() async throws -> [OutdatedAsset] {
            let answer = await run("project.outdated", [:], .agent)
            if let error = answer.error { throw error }
            return try JSONDecoder().decode([OutdatedAsset].self, from: #require(answer.result["assets"]).data())
        }
        func rebuild(_ id: String) async throws -> [Asset] {
            let job = try #require(await run("asset.rebuild", ["asset": .string(id)]).job)
            #expect(try await jobs.wait(job).state == .done)
            return try await center.settle(into: store)
        }
    }

    @Test func aChainCatchesUpInPlace() async throws {
        let b = try await Bench(), chain = try await b.chain(), ids = chain.map(\.id)
        var list = try await b.outdated()
        #expect(list.map(\.id) == [ids[1], ids[2]] && list.map(\.follows) == [false, true] && list.map(\.after) == [[], [ids[1]]])
        #expect(list.allSatisfy { $0.command == "dummy.run" && $0.job && !$0.gpu && $0.timeLimit == 30 && $0.diskEstimate == 1000 && $0.problem == nil })
        let steps = await b.store.history().count

        #expect(try await b.rebuild(ids[1]).map(\.id) == [ids[1]])
        let second = try await b.store.asset(ids[1])
        #expect(second.name == "Second" && second.path == chain[1].path && second.origin?.command == "dummy.run")
        #expect(try await b.text(ids[1]) == "mud used")
        #expect(try await b.state(ids[1]) == .current)
        #expect(try await b.state(ids[2]) == .outOfDate)
        #expect(await b.store.history().count == steps + 1)
        list = try await b.outdated()
        #expect(list.map(\.id) == [ids[2]] && list.first?.follows == false)

        _ = try await b.rebuild(ids[2])
        #expect(try await b.text(ids[2]) == "mud used used")
        #expect(try await b.outdated().isEmpty)
        #expect(await b.store.assets().count == 3)

        // One step takes one rebuild back, with its file and its origin.
        _ = try await b.store.undo()
        _ = try await b.store.undo()
        #expect(try await b.store.asset(ids[1]) == chain[1])
        #expect(try await b.text(ids[1]) == "clay used")
        #expect(try await b.store.asset(ids[2]) == chain[2])
        _ = try await b.store.redo()
        #expect(try await b.store.asset(ids[1]) == second)
        #expect(try await b.text(ids[1]) == "mud used")
    }

    @Test(arguments: ["edited", "changed outside", "removed", "removed and undone", "renamed"]) func theAssetChangesWhileTheJobRuns(_ how: String) async throws {
        let b = try await Bench(), id = try await b.chain()[1].id
        let job = try #require(await b.run("asset.rebuild", ["asset": .string(id)]).job)
        try await b.jobs.wait(job)
        switch how {
        case "edited": _ = try await b.store.replace(id, staged: b.stage("mine"), origin: nil, caller: .hand)
        case "changed outside":
            let asset = try await b.store.asset(id)
            try Data("theirs".utf8).write(to: b.store.url(of: asset))
        case "renamed": _ = try await b.store.rename(id, to: "Other", caller: .hand)
        default:
            try await b.store.remove(id, caller: .hand)
            if how == "removed and undone" { _ = try await b.store.undo() }
        }
        let made = try #require(try await b.center.settle(into: b.store).first)
        #expect(try await b.text(made.id) == "mud used")
        let stays = how == "renamed" || how == "removed and undone"
        #expect((made.id == id) == stays)
        #expect(made.name == ["edited": "Second 2", "changed outside": "Second 2", "renamed": "Other"][how, default: "Second"])
        if how == "edited" { #expect(try await b.text(id) == "mine") }
        if how == "changed outside" { #expect(try await b.text(id) == "theirs") }
        #expect(try await b.center.settle(into: b.store).isEmpty)
        #expect(try await b.center.job(job).asset == made.id)
    }

    /// A job folder from before this has no such file.
    @Test func anOldJobFolderAddsANewAsset() async throws {
        let b = try await Bench(), id = try await b.chain()[1].id
        let job = try #require(await b.run("asset.rebuild", ["asset": .string(id)]).job)
        try await b.jobs.wait(job)
        try FileManager.default.removeItem(at: b.jobs.folder(job).url.appending(path: "replaces.json"))
        #expect(try await b.jobs.newCenter().settle(into: b.store).map(\.name) == ["Second 2"])
        #expect(try await b.text(id) == "clay used")
    }

    /// As if the process stopped after the step and before the job was marked.
    @Test func aCrashAfterTheStepDoesNotAddItAgain() async throws {
        let b = try await Bench(), id = try await b.chain()[1].id
        let job = try #require(await b.run("asset.rebuild", ["asset": .string(id)]).job)
        let done = try await b.jobs.wait(job), folder = try b.jobs.folder(job), output = folder.output.appending(path: "made.dummy")
        let made = try Data(contentsOf: output)
        _ = try await b.center.settle(into: b.store)
        let steps = await b.store.history().count
        try made.write(to: output)
        try folder.write(done)
        #expect(try await b.jobs.newCenter().settle(into: b.store).map(\.id) == [id])
        #expect(await b.store.assets().count == 3)
        #expect(await b.store.history().count == steps)
    }

    @Test func aCycleEnds() async throws {
        let b = try await Bench()
        let one = try await b.add("One", text: "1"), two = try await b.add("Two", from: one, text: "2"), three = try await b.add("Three", from: two, text: "3")
        func origin(_ from: Asset) -> Origin { Origin(command: "dummy.run", settings: ["material": .string(from.id)], sources: [AssetSource(asset: from.id, sha256: "old", role: "material")]) }
        _ = try await b.store.replace(one.id, staged: b.stage("1b"), origin: origin(two), caller: .hand)
        let own = try await b.add("Own", text: "4")
        _ = try await b.store.replace(own.id, staged: b.stage("4b"), origin: origin(own), caller: .hand)
        let list = try await b.outdated()
        #expect(Set(list.map(\.id)) == [one.id, two.id, own.id] && list.allSatisfy { $0.problem?.code == "rebuild.cycle" })
        #expect(!list.contains { $0.id == three.id })   // nothing it needs is about to be rebuilt
    }

    @Test func reasonsWhyItCantBeRebuilt() async throws {
        let b = try await Bench()
        func code(_ asset: Asset) async throws -> String? {
            let listed = try await b.outdated().first { $0.id == asset.id }
            let answer = await b.run("asset.rebuild", ["asset": .string(asset.id)])
            if let listed { #expect(listed.problem?.code == answer.error?.code) }
            return answer.error?.code
        }
        let source = try await b.add("Source", text: "s")
        #expect(try await code(source) == "rebuild.noOrigin")
        // What an origin may not start, because a project can come from anyone.
        #expect(try await code(b.add("A", from: source, "job.approve", settings: ["job": 1])) == "rebuild.imported")
        #expect(try await code(b.add("B", from: source, "asset.import", settings: ["file": "x"])) == "rebuild.imported")
        let wiper = try await b.add("C", from: source, "dummy.wipe", settings: [:])
        #expect(try await code(wiper) == "rebuild.notInPlace")
        #expect(try await code(b.add("D", from: source, "gone.tool")) == "rebuild.unknownCommand")
        #expect(try await code(b.add("E", from: source, "dummy.make", settings: ["other": 1])) == "rebuild.missingInput")
        #expect(await b.store.assets().count == 6)

        let made = try await b.add("F", from: source), other = try await b.add("G", from: source)
        try Data("theirs".utf8).write(to: b.store.url(of: source))
        #expect(try await b.outdated().contains { $0.id == made.id && $0.problem?.code == "asset.changedOutside" })
        #expect(try await code(made) == "asset.changedOutside")
        try await b.store.remove(source.id, caller: .hand)
        #expect(try await code(other) == "rebuild.sourceMissing")
        #expect(try await b.center.jobs().isEmpty)
    }

    @Test func aCommandThatWorksAtOnceReplacesToo() async throws {
        let b = try await Bench()
        let id = try #require(await b.run("dummy.make", ["text": "new", "name": "Made"]).result["id"]?.stringValue)
        let origin = try await b.store.asset(id).origin
        _ = try await b.store.replace(id, staged: b.stage("edited"), origin: origin, caller: .hand)
        #expect(await b.run("asset.rebuild", ["asset": "Made"], dryRun: false).ok)
        #expect(try await b.text(id) == "new")
        #expect(try await b.store.asset(id).name == "Made")
        #expect(await b.store.assets().count == 1)
        _ = try await b.store.undo()
        #expect(try await b.text(id) == "edited")
    }

    @Test(arguments: [Caller.agent, .cli, .hand]) func aTrainingAlwaysWaits(_ caller: Caller) async throws {
        let b = try await Bench(), id = try await b.chain(second: "dummy.train")[1].id
        #expect(try await b.outdated().first?.gpu == true)
        #expect(await b.run("asset.rebuild", ["asset": .string(id)], caller, dryRun: true).ok)
        #expect(try await b.center.jobs().isEmpty)

        let job = try #require(await b.run("asset.rebuild", ["asset": .string(id)], caller).job)
        #expect(await b.run("job.approve", ["job": .int(job)], .agent).error?.code == "approval.personOnly")
        try await Task.sleep(for: .milliseconds(300))
        let status = try await b.center.job(job)
        #expect(status.state == .waitingForApproval && status.request.caller == caller && status.request.timeLimit == 30)
        #expect(try b.jobs.folder(job).worker == nil && !JobApprovals(b.jobs.environment).allows(b.jobs.root, job, status.request))
        // A second one would only be in the way.
        #expect(await b.run("asset.rebuild", ["asset": .string(id)], caller).error?.code == "rebuild.running")
        #expect(try await b.outdated().first?.problem?.code == "rebuild.running")
        #expect(try await b.center.settle(into: b.store).isEmpty)
        #expect(try await b.text(id) == "clay used")
        _ = try await b.center.cancel(job)
        #expect(await b.run("asset.rebuild", ["asset": .string(id)], caller, dryRun: true).ok)
    }
}
