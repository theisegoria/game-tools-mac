import Foundation
import Testing
@testable import GTCore

@Suite struct CompareTests {
    typealias D = AssetDifferences
    private func lines(_ a: JSONValue, _ b: JSONValue) -> [String: [D.Side]] {
        Dictionary(D.rows(a, b).map { ($0.label, [$0.first, $0.second]) }) { first, _ in first }
    }

    @Test func nestedFactsGetReadablePaths() {
        let a: JSONValue = ["size": 512, "bitsPerTexel": 2.5, "same": "x", "model": ["blendShapes": 4, "deep": ["on": true]],
                            "maps": [["name": "albedo", "pixel_format": "rgb8"], ["name": "cavity", "pixel_format": "r8"]]]
        let b: JSONValue = ["size": 1024, "bitsPerTexel": 2.5, "same": "x", "model": ["blendShapes": 4, "deep": ["on": false]],
                            "maps": [["name": "albedo", "pixel_format": "rgb16"]]]
        #expect(lines(a, b) == [
            "Size": [.value(512), .value(1024)], "Model: Deep: On": [.value(true), .value(false)],
            "Maps: albedo: Pixel format": [.value("rgb8"), .value("rgb16")], "Maps: cavity": [.value(true), .value(false)],
        ])
        #expect(D.rows(a, a).isEmpty)
    }

    @Test func whatOnlyOneHasIsShown() {
        #expect(lines(["model": ["version": 2]], ["model": .null]) == ["Model: Version": [.value(2), .none]])
        #expect(lines([:], ["tags": ["a", "b"]]) == ["Tags": [.none, .value(["a", "b"])]])
        // Nothing, an empty text and an empty list all say nothing. A whole number is itself in both forms.
        #expect(D.rows(["a": .null, "b": "", "c": 1], ["b": .null, "c": 1.0, "d": []]).isEmpty)
        #expect(D.rows(["a": 0.30000000000000004], ["a": 0.3]).isEmpty)
    }

    @Test func longListsAreSummarized() {
        let many = JSONValue.array((0..<40).map { .int($0) }), other = JSONValue.array((0..<40).map { .int($0 < 3 ? -1 : $0) })
        #expect(lines(["seeds": many], ["seeds": other]) == ["Seeds": [.items(40, different: 3), .items(40, different: 3)]])
        #expect(lines(["seeds": many], ["seeds": [1]]) == ["Seeds": [.items(40, different: nil), .items(1, different: nil)]])
        func things(_ gain: Int) -> JSONValue { .array((0..<30).map { ["name": .string("L\($0)"), "gain": .int(gain)] }) }
        #expect(lines(["layers": things(1)], ["layers": things(2)]) == ["Layers": [.items(30, different: 30), .items(30, different: 30)]])
    }

    @Test func idsHashesAndDatesAreLeftOut() {
        func facts(_ n: String) -> JSONValue {
            ["id": .string(n), "sourceSHA256": .string(n), "weights_sha256": .string(n), "createdAt": .string(n), "asset_id": .string(n), "date": .string(n),
             "stamp": .string("2026-05-0\(n)T09:30:00Z"), "token": .string(UUID().uuidString), "print": .string(String(repeating: n, count: 64))]
        }
        #expect(D.rows(facts("1"), facts("2")).isEmpty)
        // Words that only look like it stay.
        #expect(D.rows(["grid": 1, "update": 1, "valid": true, "time": 1], ["grid": 2, "update": 2, "valid": false, "time": 2]).count == 4)
    }

    @Test func originsNameTheirSources() {
        let a = Origin(command: "texture.train", settings: ["material": "id-a", "steps": 500, "from": "/Users/someone/in/a.png", "capture": "one"],
                       sources: [AssetSource(asset: "id-a", sha256: "1", role: "material")])
        let b = Origin(command: "texture.train", settings: ["material": "id-b", "steps": 900, "from": "/Users/someone/in/b.png", "capture": "two"],
                       sources: [AssetSource(asset: "id-b", sha256: "2", role: "material")])
        let rows = D.origins(a, b, names: ["id-a": "Brick", "id-b": "Moss"])
        #expect(rows.map(\.label) == ["Material", "From", "Steps"])
        #expect(rows.map(\.first) == [.value("Brick"), .value("a.png"), .value(500)] && rows[0].second == .value("Moss"))
        #expect(D.origins(a, a, names: [:]).isEmpty && D.origins(nil, nil, names: [:]).isEmpty)
        #expect(D.origins(a, nil, names: [:]).first == .init(path: [.field("command")], first: .value("texture.train"), second: .none))
    }

    // MARK: The command

    /// The list as it is with the command, whether or not ProjectModule already has it.
    private enum Tools: ModuleAwareModule {
        static let descriptor = ProjectModule.descriptor
        static let assetKinds: [AssetKind] = []
        static func commands(with modules: [any ToolModule.Type]) -> [Command] {
            ProjectModule.commands(with: modules).filter { $0.name != "asset.compare" } + [ProjectModule.compareCommand(.init(modules))]
        }
    }
    private static let registry = CommandRegistry(modules: [Tools.self, CommandFake.self])

    private func run(_ b: CommandBench, _ name: String, _ input: JSONValue, _ caller: Caller = .agent) async -> CommandAnswer {
        await b.host(with: Self.registry).execute(name, input: input, caller: caller, dryRun: false)
    }

    @Test func theCommandComparesTwoAssets() async throws {
        let b = try CommandBench()
        try #require(await b.cli("project", "init", b.project.path).code == 0)
        for (name, text) in [("One", "hi"), ("Two", "hello"), ("Three", "hi")] {
            let file = try b.write("in/\(name).note", text)
            try #require(await run(b, "asset.import", ["file": .string(file.path)], .cli).ok)
        }
        let folder = try b.write("in/Case.box/inside/a.txt", "12345").deletingLastPathComponent().deletingLastPathComponent()
        try #require(await run(b, "asset.import", ["file": .string(folder.path)], .cli).ok)

        let found = await run(b, "asset.compare", ["asset": "One", "compareWith": "Two"])
        #expect(found.ok, "\(String(describing: found.error))")
        #expect(found.result["facts"] == [["label": "Text", "first": "hi", "second": "hello", "message": "Text: hi → hello"]])
        #expect(found.result["settings"]?.arrayValue?.map { $0["label"] } == ["File"])
        #expect(found.result["bytes"] == ["first": 2, "second": 5] && found.result["sameContent"] == false && found.result["sharesSource"] == false)
        #expect(found.outputs.isEmpty)
        let said = HumanText(found).out
        #expect(said.contains("  Text: hi → hello\n"), "\(said)")

        let equal = await run(b, "asset.compare", ["asset": "One", "compareWith": "Three"])
        #expect(equal.result["facts"] == [] && equal.result["sameContent"] == true)

        #expect(await run(b, "asset.compare", ["asset": "One", "compareWith": "One"]).error?.code == "usage.sameAsset")
        #expect(await run(b, "asset.compare", ["asset": "One", "compareWith": "Case"]).error?.code == "asset.otherKind")
        #expect(await run(b, "asset.compare", ["asset": "One", "compareWith": "Nobody"]).error?.code == "asset.notFound")
    }

    @Test func aFolderCountsEverythingInIt() throws {
        let b = try CommandBench()
        _ = try b.write("Case/a", "123")
        _ = try b.write("Case/in/b", "4567")
        try FileManager.default.createSymbolicLink(at: b.base.appending(path: "Case/c"), withDestinationURL: URL(filePath: "/bin/ls"))
        #expect(try D.bytes(at: b.base.appending(path: "Case")) == 7)
    }

    @Test func sharedSourcesAreNamed() async throws {
        let b = try CommandBench()
        let store = try await ProjectStore.create(at: b.project)
        func add(_ name: String, from sources: [Asset]) async throws -> Asset {
            let file = try await store.stagingFolder().appending(path: "\(name).note")
            try Data(name.utf8).write(to: file)
            return try await store.add(staged: file, name: name, kind: "note", tool: "fake",
                                       origin: Origin(command: "fake.train", settings: [:], sources: sources.map { AssetSource(asset: $0.id, sha256: $0.sha256, role: "note") }), caller: .hand)
        }
        let root = try await add("Root", from: []), x = try await add("X", from: [root]), y = try await add("Y", from: [root])
        let found = try await D.between(x, y, kind: nil, in: store)
        #expect(found.sharedSources == ["Root"] && found.settings.isEmpty && found.facts.isEmpty && !found.sameContent)
        await store.close()
    }
}
