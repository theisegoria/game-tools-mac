import Foundation
import GTCore
import Testing
@testable import GTApp

/// Makes notes from notes. The jobs run in a small script and not in `gametools`, which doesn't know this tool.
private enum NoteFake: ToolModule {
    static let descriptor = ModuleDescriptor(id: "note", name: "Notes", symbol: "star", accent: 0, toolVersion: "1")
    static let assetKinds = [AssetKind(id: "note", fileExtension: "note", isFolder: false, inspect: { _ in [:] })]
    static func job(_ name: String, _ lane: Lane) -> Command {
        Command(name: name, summary: "Run", input: Schema([Field("from", .asset, "From", required: true), Field("name", .string, "Name"), Field("mode", .string, "For the script")]), effect: .job(lane)) { input, context in
            let project = try context.requireProject(), from = try await project.asset(input["from"]?.stringValue, kinds: ["note"]).asset
            let name = input["name"]?.stringValue ?? from.name
            guard await !project.isTaken(name, kind: "note") else { throw CommandError("asset.exists", "Taken.") }
            guard !context.dryRun else { return CommandOutput(["timeLimit": 60, "diskEstimate": 10]) }
            let job = try await context.requireJobs().enqueue(JobRequest(command: lane == .gpu ? "note.train" : "note.bake", input: input, lane: lane, caller: context.caller,
                sources: [AssetSource(asset: from.id, sha256: from.sha256, role: "from")], timeLimit: 60, diskEstimate: 10, resultName: name, resultKind: "note", tool: "note"))
            return CommandOutput(job: job.id)
        }
    }
    static let commands = [job("note.bake", .cpu), job("note.train", .gpu)]
}

@Suite(.serialized) @MainActor struct RebuildAllTests {
    /// "same" gives the old content again, "fail" ends without a result, "slow" runs until it is canceled.
    private static let script = """
    #!/bin/sh
    mode=$(sed -n 's/.*"mode" : "\\([a-z]*\\)".*/\\1/p' "$2/request.json")
    [ "$mode" = fail ] && exit 1
    if [ "$mode" = slow ]; then while [ -e "$0" ] && [ ! -e "$2/cancel" ]; do sleep 0.05; done; exit 0; fi
    if [ "$mode" = same ]; then printf old > "$2/output/made.note"; else printf "new %s" "$(basename "$2")" > "$2/output/made.note"; fi
    echo '{"file":"made.note","result":{}}' > "$2/result.json"
    """

    private func open(_ place: Place) async throws -> ProjectSession {
        try Self.script.write(to: place.idleWorker, atomically: false, encoding: .utf8)
        var environment = place.environment()
        environment.registry = CommandRegistry(modules: [ProjectModule.self, NoteFake.self])
        return try await ProjectSession.open(at: place.project, environment: environment)
    }
    private func add(_ session: ProjectSession, _ name: String, from source: Asset? = nil, _ mode: String = "bake") async throws -> Asset {
        try await session.store.add(staged: stage(session, "old"), name: name, kind: "note", tool: "note", origin: source.map {
            Origin(command: mode == "train" ? "note.train" : "note.bake", settings: ["from": .string($0.id), "name": .string(name), "mode": .string(mode)],
                   sources: [AssetSource(asset: $0.id, sha256: $0.sha256, role: "from")])
        }, caller: .hand)
    }
    private func stage(_ session: ProjectSession, _ text: String) async throws -> URL {
        let url = try await session.store.stagingFolder().appending(path: "x.note")
        try Data(text.utf8).write(to: url)
        return url
    }
    private func change(_ session: ProjectSession, _ asset: Asset) async throws {
        _ = try await session.store.replace(asset.id, staged: stage(session, "changed"), origin: nil, caller: .hand)
        await session.refreshNow()
    }
    private func text(_ session: ProjectSession, _ asset: Asset) async throws -> String {
        try String(contentsOf: session.store.url(of: await session.store.asset(asset.id)), encoding: .utf8)
    }

    /// First, a bake, a training of it and a bake of that. Beside them another bake of First.
    private func chain(_ session: ProjectSession, second: String = "bake") async throws -> (first: Asset, second: Asset, third: Asset, fourth: Asset, side: Asset) {
        let first = try await add(session, "First"), second = try await add(session, "Second", from: first, second)
        let third = try await add(session, "Third", from: second, "train"), fourth = try await add(session, "Fourth", from: third)
        let side = try await add(session, "Side", from: first)
        try await change(session, first)
        return (first, second, third, fourth, side)
    }

    @Test func aDeclinedTrainingStopsOnlyWhatNeedsIt() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await open(place), made = try await chain(session), all = RebuildAll(session)
        await all.load()
        func item(_ asset: Asset) -> RebuildAll.Item? { all.items.first { $0.id == asset.id } }
        #expect(all.problem == nil && Set(all.items.map(\.id)) == Set([made.second, made.third, made.fourth, made.side].map(\.id)))
        #expect(item(made.third)?.asset.gpu == true && item(made.third)?.asset.follows == true && item(made.second)?.asset.follows == false)
        all.start()
        #expect(all.isRunning)
        try await until(20, "the training asks") { item(made.third)?.state == .needsApproval && item(made.side)?.state == .done }
        #expect(item(made.second)?.state == .done && item(made.fourth)?.state == .waiting)
        // Nobody but the person lets it start.
        try await pause(.milliseconds(600))
        let job = try #require(item(made.third)?.job)
        #expect(try await session.center.job(job).state == .waitingForApproval)
        #expect(try await text(session, made.third) == "old")
        #expect(try await text(session, made.second).hasPrefix("new"))

        session.perform(.cancelJob(job))
        await all.finish()
        #expect(!all.isRunning && item(made.third)?.state == .skipped(String(localized: "It was declined.")))
        #expect(item(made.fourth)?.state == .skipped(String(localized: "\("Third") was not rebuilt.")))
        #expect(try await text(session, made.third) == "old")
        #expect(try await text(session, made.fourth) == "old")
        #expect(await session.store.assets().count == 5)
        #expect(session.questions.isEmpty)
        await session.close()
    }

    @Test func anApprovedTrainingLetsTheRestGoOn() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await open(place), made = try await chain(session), all = RebuildAll(session)
        await all.load()
        all.start()
        func item(_ asset: Asset) -> RebuildAll.Item? { all.items.first { $0.id == asset.id } }
        try await until(20, "the training asks") { item(made.third)?.state == .needsApproval }
        session.perform(.approve(try #require(item(made.third)?.job)))
        await all.finish()
        #expect(all.items.allSatisfy { $0.state == .done }, "\(all.items.map(\.state))")
        await all.load()
        #expect(all.items.isEmpty)
        #expect(Set(await session.store.assets().map(\.name)) == ["First", "Second", "Third", "Fourth", "Side"])
        await session.close()
    }

    @Test func aFailedOneAndAChoice() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await open(place), made = try await chain(session, second: "fail"), all = RebuildAll(session)
        await all.load()
        all.start([made.second.id, made.third.id])
        await all.finish()
        func state(_ asset: Asset) -> RebuildAll.State? { all.items.first { $0.id == asset.id }?.state }
        guard case .failed? = state(made.second) else { Issue.record("\(String(describing: state(made.second)))"); return }
        #expect(state(made.third) == .skipped(String(localized: "\("Second") was not rebuilt.")))
        // Not chosen, so not touched.
        #expect(state(made.side) == .waiting && all.items.first { $0.id == made.side.id }?.isChosen == false)
        #expect(try await text(session, made.side) == "old")
        await session.close()
    }

    @Test func aSourceThatComesOutTheSameNeedsNoMore() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await open(place), made = try await chain(session, second: "same"), all = RebuildAll(session)
        await all.load()
        all.start([made.second.id, made.third.id])
        await all.finish()
        #expect(all.items.first { $0.id == made.second.id }?.state == .done)
        #expect(all.items.first { $0.id == made.third.id }?.state == .skipped(String(localized: "It is up to date.")))
        await session.close()
    }

    @Test func cancelStopsTheRun() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await open(place), made = try await chain(session, second: "slow"), all = RebuildAll(session)
        await all.load()
        all.start([made.second.id, made.third.id])
        try await until(20, "a job") { all.items.contains { $0.job != nil } }
        all.cancel()
        await all.finish()
        #expect(!all.isRunning && !all.isCanceling)
        #expect(all.items.filter(\.isChosen).allSatisfy { $0.state == .skipped(String(localized: "Canceled.")) }, "\(all.items.map(\.state))")
        #expect(try await session.center.jobs().map(\.state) == [.canceled])
        await session.close()
    }

    @Test func closingTheProjectEndsTheRun() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await open(place), made = try await chain(session, second: "slow"), all = RebuildAll(session)
        await all.load()
        all.start([made.second.id, made.third.id])
        try await until(20, "a job") { all.items.contains { $0.job != nil } }
        #expect(await session.close())
        await all.finish()
        #expect(!all.isRunning && all.items.filter(\.isChosen).allSatisfy { $0.state == .skipped(String(localized: "The project was closed.")) })
        await all.load()
        #expect(all.problem != nil)
    }

    @Test func theRebuildButtonWorksInPlace() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await open(place), made = try await chain(session)
        await session.rebuild(made.side.id)
        try await until(20, "the new version") { session.records[made.side.id]?.sha256 != made.side.sha256 }
        #expect(session.records.count == 5 && session.records[made.side.id]?.name == "Side" && session.questions.isEmpty)
        #expect(try await session.store.state(of: session.store.asset(made.side.id)) == .current)
        await session.rebuild(made.first.id)
        #expect(session.questions.last?.title == String(localized: "This can't be rebuilt"))
        await session.close()
    }
}
