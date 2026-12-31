import Foundation
import Testing
@testable import GTCore

/// A pretend tool of a kind that has variations. Its file is a JSON object of numbers.
private enum FakeTerrain: ToolModule {
    static let descriptor = ModuleDescriptor(id: "terrain", name: "Fake", symbol: "star", accent: 0, toolVersion: "1")
    static let assetKinds = [AssetKind(id: "terrain", fileExtension: "land", isFolder: false, inspect: { try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: $0)) })]
    static let commands = [Command(
        name: "terrain.set", summary: "Change one value",
        input: Schema([Field("terrain", .asset, "The landscape", required: true, position: 0), Field("setting", .string, "Its name", required: true, position: 1),
                       Field("value", .string, "The value", required: true, position: 2)]), effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, _) = try await project.asset(input["terrain"]?.stringValue, kinds: ["terrain"])
        guard case .object(var all) = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url)) else { throw CommandError("fake.broken", "Broken.") }
        guard let value = Double(input["value"]?.stringValue ?? ""), value <= 4 else { throw CommandError("usage.outOfRange", "Too much.") }
        all[input["setting"]?.stringValue ?? ""] = .number(value)
        if context.dryRun { return CommandOutput() }
        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: "new.land")
        try JSONValue.object(all).data().write(to: staged)
        _ = try await project.replace(asset.id, staged: staged, origin: Origin(command: "terrain.set", settings: ["setting": "x", "value": "y"]), caller: context.caller)
        return CommandOutput(warnings: ["Careful."])
    }]
}

@Suite struct VariationTests {
    private struct Bench {
        let folder: URL, state: URL, store: ProjectStore, asset: Asset
        init(origin: Origin? = nil) async throws {
            let base = FileManager.default.temporaryDirectory.appending(path: "gt-vary-\(UUID().uuidString)")
            folder = base.appending(path: "Game"); state = base
            store = try await ProjectStore.create(at: folder, environment: ["GAMETOOLS_STATE_DIR": base.appending(path: "state").path])
            let staged = try await store.stagingFolder().appending(path: "a.land")
            try Data(#"{"rain":1,"relief":80}"#.utf8).write(to: staged)
            asset = try await store.add(staged: staged, name: "Hills", kind: "terrain", tool: "terrain", origin: origin, caller: .hand)
        }
        func vary(_ settings: JSONValue, name: String = "Hills 2", dryRun: Bool = false) async throws -> CommandOutput {
            let command = try #require(VariationCommands.commands(with: [ProjectModule.self, FakeTerrain.self]).first)
            return try await command.run(["asset": .string(asset.id), "name": .string(name), "settings": settings],
                                         CommandContext(caller: .agent, project: store, jobs: nil, dryRun: dryRun))
        }
        func staged() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path + "/.gametools/staging")) ?? [] }
        func close() async { await store.close(); try? FileManager.default.removeItem(at: state) }
    }

    private func setting(_ current: JSONValue?, _ range: ClosedRange<Double> = 0...4, whole: Bool = false) -> VariationSetting {
        VariationSetting(name: "rain", range: range, isWhole: whole, current: current)
    }

    @Test func theCurrentValueIsInTheMiddle() throws {
        #expect(setting(2).suggested == 1...3)
        #expect(setting(0.5).suggested == 0...1)
        #expect(setting(0).suggested == 0...1 && setting(4).suggested == 3...4)
        #expect(setting(nil).suggested == 1...3)
        #expect(setting(19, 0...999, whole: true).suggested == 0...38)
        let values = try setting(0.3).values(from: 0.1, to: 0.5, steps: 5)
        #expect(values == [0.1, 0.2, 0.3, 0.4, 0.5])
        #expect(values.filter(setting(.number(0.30000001)).isCurrent) == [0.3])
        #expect(try setting(1, whole: true).values(from: 1, to: 2, steps: 5) == [1, 2])
        #expect(throws: CommandError.self) { try setting(1).values(from: 0, to: 5, steps: 3) }
        #expect(throws: CommandError.self) { try setting(1).values(from: 0, to: 1, steps: 0) }
    }

    @Test func aPlanHasAtMost25Combinations() throws {
        let a = setting(1), b = VariationSetting(name: "relief", range: 5...500)
        let five: [JSONValue] = [1, 2, 3, 4, 5]
        let plan = try VariationPlan(asset: "x", axes: [.init(a, five), .init(b, five)])
        #expect(plan.combinations.count == 25 && plan.combinations[1] == ["rain": 2, "relief": 1] && plan.combinations[5] == ["rain": 1, "relief": 2])
        for axes: [VariationPlan.Axis] in [[], [.init(a, [])], [.init(a, [1, 1])], [.init(a, five), .init(a, five)], [.init(a, five), .init(b, five + [6])],
                                           [.init(a, five), .init(b, [1]), .init(setting(1), [1])]] {
            #expect(throws: CommandError.self) { try VariationPlan(asset: "x", axes: axes) }
        }
    }

    @Test func aVariationIsOneStepAndLeavesTheOriginal() async throws {
        let b = try await Bench(origin: Origin(command: "asset.import", settings: ["license": "CC-BY"]))
        let before = try Data(contentsOf: b.store.url(of: b.asset)), steps = await b.store.history().count
        let output = try await b.vary(["rain": 2.5, "relief": 3])
        #expect(output.warnings == ["Careful."] && output.outputs.count == 1)
        let made = try await b.store.asset("Hills 2")
        #expect(try FakeTerrain.assetKinds[0].inspect(b.store.url(of: made)) == ["rain": 2.5, "relief": 3])
        #expect(made.origin?.command == "asset.vary" && made.origin?.settings["license"] == "CC-BY" && made.origin?.settings["from"] == "Hills")
        #expect(made.origin?.settings["settings"]?["rain"] == 2.5 && made.origin?.settings["setting"] == nil)
        #expect(try Data(contentsOf: b.store.url(of: b.asset)) == before)
        let after = await b.store.history()
        #expect(after.count == steps + 1 && after.last?.caller == .agent)
        #expect(b.staged().isEmpty)
        _ = try await b.store.undo()
        #expect(await b.store.assets().map(\.name) == ["Hills"])
        await b.close()
    }

    @Test func aRefusedOneLeavesNothing() async throws {
        let b = try await Bench()
        for settings: JSONValue in [["rain": 9], [:], ["rain": [1]]] {
            await #expect(throws: CommandError.self) { try await b.vary(settings) }
            await #expect(throws: CommandError.self) { try await b.vary(settings, dryRun: true) }
        }
        await #expect(throws: CommandError.self) { try await b.vary(["rain": 2], name: "a/b") }
        await #expect(throws: CommandError.self) { try await b.vary(["rain": 2], name: "Hills") }
        _ = try await b.vary(["rain": 2], dryRun: true)
        #expect(await b.store.assets().count == 1 && b.staged().isEmpty)
        try Data("{}".utf8).write(to: b.store.url(of: b.asset))
        await #expect(throws: CommandError.self) { try await b.vary(["rain": 2]) }
        await b.close()
    }

    @Test func theNextOpenRemovesWhatACrashLeft() async throws {
        let b = try await Bench()
        let work = try await b.store.stagingFolder()
        let copy = try await Variations.copy(b.asset, file: b.store.url(of: b.asset), with: ["rain": 3], commands: FakeTerrain.commands, in: work.appending(path: "1"))
        #expect(FileManager.default.fileExists(atPath: copy.file.path) && b.staged().count == 1)
        // A tool's preview command finds its folder in the copy.
        let preview = try PreviewFiles.save(Data([1]), label: "a", copy)
        #expect(FileManager.default.fileExists(atPath: copy.root.appending(path: preview.path).path))
        #expect(await b.store.assets().count == 1)
        await b.store.close()
        let again = try await ProjectStore.open(at: b.folder, environment: ["GAMETOOLS_STATE_DIR": b.state.appending(path: "state").path])
        #expect(b.staged().isEmpty)
        await again.close()
        await b.close()
    }

    @Test func settingsComeFromTheCommands() {
        let facts: JSONValue = ["controls": ["rain": 1.2, "seed": 7], "landform": .null]
        let create = Command(name: "terrain.create", summary: "", input: Schema([Field("landform", .choice(["valley", "canyon"]), "")]), effect: .write) { _, _ in CommandOutput() }
        let found = Variations.settings(kind: "terrain", facts: facts, commands: FakeTerrain.commands + [create])
        #expect(found.map(\.name) == ["rain", "seed"] && found[0].current == 1.2 && found[1].isWhole)
        let shaped = Variations.settings(kind: "terrain", facts: ["landform": "canyon"], commands: FakeTerrain.commands + [create])
        #expect(shaped.map(\.choices) == [["valley", "canyon"]])
        #expect(Variations.settings(kind: "light", facts: facts, commands: FakeTerrain.commands).isEmpty)
    }
}
