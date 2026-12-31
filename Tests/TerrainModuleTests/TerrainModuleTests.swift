import Foundation
import GTCore
import ImageIO
import TerrainStudioKit
import Testing
@testable import TerrainModule

private let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../../Terrain Studio/Examples").standardizedFileURL

/// A real project in a temporary folder. Its jobs are real too, but there is no worker to run them.
private struct Bench {
    let folder: URL
    let store: ProjectStore
    let jobs: JobCenter
    let registry = CommandRegistry(modules: [TerrainModule.self])

    init() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "gt-terrain-\(UUID().uuidString)")
        setenv("GAMETOOLS_STATE_DIR", FileManager.default.temporaryDirectory.appending(path: "gt-terrain-state").path, 1)
        store = try await ProjectStore.create(at: folder)
        jobs = JobCenter(projectRoot: folder, workerExecutable: URL(filePath: "/usr/bin/false"))
    }
    func run(_ name: String, _ input: JSONValue, dry: Bool = false, allowRead: [URL]? = nil) async -> CommandAnswer {
        await registry.run(name, input: input, context: CommandContext(caller: allowRead == nil ? .cli : .agent, project: store, jobs: jobs, dryRun: dry, allowRead: allowRead))
    }
    func file(_ path: String) -> URL { folder.appending(path: path) }
    func tree() throws -> [String] { try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted() }
    func close() async { await store.close(); try? FileManager.default.removeItem(at: folder) }
}

/// Every file below a folder, by relative path.
private func contents(_ folder: URL) throws -> [String: Data] {
    var files: [String: Data] = [:]
    for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
        let url = folder.appending(path: path)
        if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true { files[path] = try Data(contentsOf: url) }
    }
    return files
}

private func temporary(_ ending: String) -> URL { FileManager.default.temporaryDirectory.appending(path: "gt-own-\(UUID().uuidString)\(ending)") }

@Suite(.serialized) struct TerrainModuleTests {
    @Test func commandListIsSoundAndSafe() {
        let registry = CommandRegistry(modules: [TerrainModule.self])
        #expect(registry.problems(plainText: ["terrain.export.profile", "terrain.export.name"]) == [])
        #expect(registry.commands.map(\.name) == ["check", "create", "export", "inspect", "preview", "set", "train"].map { "terrain.\($0)" })
        for command in registry.commands where command.name != "terrain.train" { #expect(command.effect == .read || command.effect == .write) }
        #expect(TerrainModule.train.effect == .job(.gpu))
        #expect(TerrainModule.descriptor.toolVersion == Studio.version)
    }

    @Test func createSetUndo() async throws {
        let b = try await Bench()
        let made = await b.run("terrain.create", ["name": "Hills", "landform": "canyon", "size": "129", "seed": 7])
        #expect(made.ok, "\(made.error as Any)")
        let path = b.file("Assets/Hills.terrainproject")
        let original = try Data(contentsOf: path)
        let first = try Project.read(original)
        #expect(first.name == "Hills" && first.sourceLandform == .canyon && first.samplesPerSide == 129 && first["seed"] == 7)
        #expect(try made.outputs == [OutputFile(path: "Assets/Hills.terrainproject", size: original.count, sha256: FileHash.sha256(of: path))])

        let set = await b.run("terrain.set", ["terrain": "Hills", "setting": "rain", "value": "2.5"])
        #expect(set.ok && set.result["before"]?.doubleValue == 1.2, "\(set.error as Any)")
        #expect(try Project.read(Data(contentsOf: path))["rain"] == 2.5)
        #expect(try set.outputs.first?.sha256 == FileHash.sha256(of: path))
        #expect(try await b.store.undo() != nil)
        #expect(try Data(contentsOf: path) == original)
        #expect(try await b.store.redo() != nil)
        #expect(try Data(contentsOf: path) != original)

        for (setting, value) in [("size", "65"), ("landform", "islands"), ("relief", "90.5"), ("warp", "0.5"), ("waterEnabled", "1"), ("waterTicks", "4")] {
            let answer = await b.run("terrain.set", ["terrain": "Hills", "setting": .string(setting), "value": .string(value)])
            #expect(answer.ok && answer.result["changed"] == true, "\(setting): \(answer.error as Any)")
        }
        // An untouched layer control stays out of the file, as in the tool.
        let same = await b.run("terrain.set", ["terrain": "Hills", "setting": "pickup", "value": "1"])
        #expect(same.ok && same.result["changed"] == false && same.outputs.isEmpty)
        #expect(try Project.read(Data(contentsOf: path)).values["pickup"] == nil)
        let facts = await b.run("terrain.inspect", ["terrain": "Hills"]).result["facts"]
        #expect(facts?["controls"]?["relief"]?.doubleValue == 90.5 && facts?["size"] == 65 && facts?["landform"] == "islands")
        await b.close()
    }

    @Test func strokesAndPlants() async throws {
        let b = try await Bench()
        var project = Project()
        project["power"] = 6
        project.brushes = [BrushLayer(kind: .raise, path: [SIMD2(0.3, 0.3), SIMD2(0.6, 0.6)], radius: 0.05, strength: 0.4)]
        project.scatterLayers = [ScatterLayer()]
        let source = temporary(".terrainproject")
        defer { try? FileManager.default.removeItem(at: source) }
        try project.encoded().write(to: source)
        #expect(await b.run("terrain.create", ["name": "Hills", "from": .string(source.path)]).ok)
        for (setting, value) in [("stroke.1.strength", "0.9"), ("stroke.1.radius", "0.1"), ("stroke.1.enabled", "false"), ("scatter.ground-cover.density", "120"),
                                 ("scatter.ground-cover.seed", "4"), ("scatter.ground-cover.maxSlope", "20")] {
            let answer = await b.run("terrain.set", ["terrain": "Hills", "setting": .string(setting), "value": .string(value)])
            #expect(answer.ok && answer.result["changed"] == true, "\(setting): \(answer.error as Any)")
        }
        let saved = try Project.read(Data(contentsOf: b.file("Assets/Hills.terrainproject")))
        #expect(saved.brushes?.first?.strength == 0.9 && saved.brushes?.first?.enabled == false && saved.brushes?.first?.path == project.brushes?.first?.path)
        #expect(saved.scatterLayers?.first?.densityPerHectare == 120 && saved.scatterLayers?.first?.seed == 4)
        await b.close()
    }

    @Test func heightMapsComeIn() async throws {
        let b = try await Bench()
        let map = temporary(".pgm")
        defer { try? FileManager.default.removeItem(at: map) }
        try (Data("P5\n65 65\n255\n".utf8) + Data((0..<65 * 65).map { UInt8($0 % 65 * 3) })).write(to: map)
        let made = await b.run("terrain.create", ["name": "Ramp", "heights": .string(map.path), "size": "65"])
        #expect(made.ok, "\(made.error as Any)")
        // The tool's own import gives the same project.
        var own = try Engine.importing(Data(contentsOf: map), named: map.lastPathComponent, into: Project())
        own.name = "Ramp"; own["power"] = 6
        #expect(try Data(contentsOf: b.file("Assets/Ramp.terrainproject")) == own.encoded())
        #expect(await b.run("terrain.check", ["terrain": "Ramp"]).ok)
        #expect(await b.run("terrain.preview", ["terrain": "Ramp"]).ok)
        #expect(await b.run("terrain.set", ["terrain": "Ramp", "setting": "landform", "value": "canyon"]).error?.code == "usage.notUsed")
        await b.close()
    }

    /// Only a .u16 map keeps its size. The others are fitted to the landscape, which costs detail or makes it up.
    @Test func resampledHeightsAreNoSurprise() async throws {
        let b = try await Bench(), folder = b.folder.appending(path: "Maps")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func map(_ name: String, _ side: Int, _ head: String = "") throws -> String {
            let url = folder.appending(path: name)
            let samples = head.isEmpty ? Data((0..<side * side).flatMap { [UInt8($0 % 200), UInt8(1)] }) : Data((0..<side * side).map { UInt8($0 % side) })
            try (Data(head.utf8) + samples).write(to: url)
            return url.path
        }
        let cases: [(String, String?, String?)] = [
            (try map("Small.pgm", 65, "P5\n# made by hand\n65 65\n255\n"), nil, "Small.pgm has 65 samples a side and the landscape 257"),
            (try map("Small.pgm", 65, "P5 65 65 255\n"), "65", nil), (try map("Odd.r16", 100), "129", "Odd.r16 has 100 samples a side and the landscape 129"),
            (try map("Whole.r16", 257), nil, nil), (try map("Exact.u16", 129), nil, nil),
        ]
        for (path, size, expected) in cases {
            let made = await b.run("terrain.create", ["name": "Map", "heights": .string(path), "size": size.map(JSONValue.string) ?? .null], dry: true)
            let found = made.warnings.filter { $0.contains("resampled") }
            #expect(made.ok && found.count == (expected == nil ? 0 : 1) && found.allSatisfy { $0.hasPrefix(expected ?? "") }, "\(path): \(made)")
        }
        let wrong = { (path: String) in await b.run("terrain.create", ["name": "Map", "heights": .string(path)], dry: true).error?.next }
        #expect(await wrong(try map("Uneven.u16", 100))?.contains("65, 129, 257") == true)
        await b.close()
    }

    @Test func historyInsideTheFileSurvives() async throws {
        let b = try await Bench()
        let source = examples.appending(path: "History.terrainproject")
        let made = await b.run("terrain.create", ["name": "Old", "from": .string(source.path)])
        #expect(made.ok, "\(made.error as Any)")
        let path = b.file("Assets/Old.terrainproject")
        #expect(try Data(contentsOf: path) == Data(contentsOf: source))
        let before = try HistoryTimeline(data: Data(contentsOf: path), tool: Studio.cli)
        let set = await b.run("terrain.set", ["terrain": "Old", "setting": "rain", "value": "3.3"])
        #expect(set.ok, "\(set.error as Any)")
        var after = try HistoryTimeline(data: Data(contentsOf: path), tool: Studio.cli)
        try after.verify()
        #expect(after.enrolled && after.undoName == "Set rain" && after.cursor == before.cursor + 1)
        try after.undo()
        #expect(after.current == before.current)
        #expect(await b.run("terrain.check", ["terrain": "Old"]).ok)
        await b.close()
    }

    /// The same calls as `terrain-studio export`, `export-maps` and `gameplay`. Its command line is a thin shell around them.
    @Test(arguments: ["Glade", "Water/StillPool", "Landforms/Islands", "plants"]) func exportsMatchTheToolsOwnCommand(_ example: String) async throws {
        let b = try await Bench()
        var source = examples.appending(path: example + ".terrainproject")
        if example == "plants" {
            // Plants, caves and moving water in one landscape.
            var project = Project()
            project["power"] = 6; project["waterEnabled"] = 1; project["waterTicks"] = 3; project["waterRain"] = 2
            project.scatterLayers = [ScatterLayer()]
            project.volume = VolumeStack(cellM: 1, layers: [VolumeLayer(operation: .carve, shape: .sphere, material: 2, points: [SIMD3(32, 30, 32)], radius: 6)])
            source = temporary(".terrainproject")
            try project.encoded().write(to: source)
        }
        defer { if example == "plants" { try? FileManager.default.removeItem(at: source) } }
        let made = await b.run("terrain.create", ["name": "Land", "from": .string(source.path)])
        #expect(made.ok, "\(made.error as Any)")
        let asset = b.file("Assets/Land.terrainproject").path
        let cases: [(JSONValue, String, (String) -> [String])] = [
            (["terrain": "Land"], "Land.terrain", { ["export", asset, "--out", $0] }),
            (["terrain": "Land", "format": "maps"], "Land Maps", { ["export-maps", asset, "--out", $0] }),
            (["terrain": "Land", "format": "traversal", "maxGrade": 40, "maxDepth": 300], "Land Traversal",
             { ["gameplay", asset, "--max-grade-pct", "40", "--max-depth-mm", "300", "--out", $0] }),
        ]
        for (input, name, command) in cases {
            let answer = await b.run("terrain.export", input)
            #expect(answer.ok, "\(name): \(answer.error as Any)")
            let own = temporary(name.hasSuffix(".terrain") ? ".terrain" : "")
            defer { try? FileManager.default.removeItem(at: own) }
            let arguments = command(own.path)
            _ = try arguments[0] == "export" ? Engine.exportCommand(arguments) : Engine.run(arguments)
            let ours = try contents(b.file("Exports/terrain/\(name)")), theirs = try contents(own)
            #expect(!ours.isEmpty && ours.keys.sorted() == theirs.keys.sorted())
            for (path, bytes) in ours { #expect(bytes == theirs[path], "\(name)/\(path)") }
            #expect(answer.outputs.last?.path == "Exports/terrain/\(name).origin.json")
            for output in answer.outputs { #expect(try FileHash.sha256(of: b.file(output.path)) == output.sha256) }
            #expect(await b.run("terrain.export", input).error?.code == "export.exists")
        }
        await b.close()
    }

    @Test func projectExportGivesTheSameFiles() async throws {
        let b = try await Bench()
        let registry = CommandRegistry(modules: [ProjectModule.self, TerrainModule.self])
        _ = await b.run("terrain.create", ["name": "Land", "size": "129"])
        try FileManager.default.createDirectory(at: b.file("Profiles"), withIntermediateDirectories: true)
        let profile: JSONValue = ["name": "all", "upAxis": "y", "units": "m", "normalY": "+y", "layout": "{name}", "formats": ["terrain": ["source", "terrain", "maps", "traversal"]]]
        try profile.data().write(to: b.file("Profiles/all.json"))
        let answer = await registry.run("project.export", input: ["profile": "all"], context: CommandContext(caller: .cli, project: b.store, jobs: nil))
        #expect(answer.ok, "\(answer.error as Any)")
        for (format, name) in [("terrain", "Land.terrain"), ("maps", "Land Maps"), ("traversal", "Land Traversal")] {
            #expect(await b.run("terrain.export", ["terrain": "Land", "format": .string(format)]).ok)
            let one = try contents(b.file("Exports/terrain/\(name)"))
            #expect(try !one.isEmpty && one == contents(b.file("Exports/all/Export/Land/\(name)")))
        }
        #expect(answer.warnings.isEmpty)
        #expect(try Data(contentsOf: b.file("Exports/all/Export/Land/Land.terrainproject")) == Data(contentsOf: b.file("Assets/Land.terrainproject")))
        await b.close()
    }

    /// The profiles that ship with Game Tools, and one that wants what the tool cannot write.
    @Test func profilesAndTheirAxes() async throws {
        let b = try await Bench()
        let registry = CommandRegistry(modules: [ProjectModule.self, TerrainModule.self])
        func export(_ profile: String) async -> CommandAnswer {
            await registry.run("project.export", input: ["profile": .string(profile)], context: CommandContext(caller: .cli, project: b.store, jobs: nil))
        }
        _ = await b.run("terrain.create", ["name": "Land", "size": "65"])
        let generic = await export("generic")
        #expect(generic.ok && generic.warnings.isEmpty, "\(generic.error as Any) \(generic.warnings)")
        #expect(FileManager.default.fileExists(atPath: b.file("Exports/generic/Export/terrain/Land/Land.terrain/scene.gltf").path))
        #expect(FileManager.default.fileExists(atPath: b.file("Exports/generic/Export/terrain/Land/Land Maps/height.png").path))
        let blender = await export("blender")
        // The landscape is glTF, which every importer turns by itself.
        #expect(blender.ok && blender.warnings.isEmpty, "\(blender.error as Any) \(blender.warnings)")
        // The files themselves are the same.
        #expect(try contents(b.file("Exports/blender/Export/terrain/Land/Land.terrain")) == contents(b.file("Exports/generic/Export/terrain/Land/Land.terrain")))

        try FileManager.default.createDirectory(at: b.file("Profiles"), withIntermediateDirectories: true)
        let profile: JSONValue = ["name": "small", "upAxis": "z", "units": "cm", "normalY": "+y", "layout": "{name}", "formats": ["terrain": ["source", "terrain", "maps", "traversal"]]]
        try profile.data().write(to: b.file("Profiles/small.json"))
        let small = await export("small")
        #expect(small.ok && small.warnings.filter { $0.contains("asks for units cm") }.count == 3 && !small.warnings.contains { $0.contains("upAxis") }, "\(small.warnings)")
        let note = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: b.file("Exports/small/Export/Land/origin.json")))
        #expect(note["data"] == ["terrain": ["units": "m"], "maps": ["units": "m"], "traversal": ["units": "m"]])

        // Plants and rocks lie beside the glTF as plain positions, so those do need a word.
        var project = try Project.read(Data(contentsOf: b.file("Assets/Land.terrainproject")))
        project.scatterLayers = [ScatterLayer()]
        #expect(TerrainModule.convention(project, "terrain") == .yUpMeters && TerrainModule.convention(project, "maps") == DataConvention(units: .m))
        await b.close()
    }

    @Test func meshOptionsMatchToo() async throws {
        let b = try await Bench()
        _ = await b.run("terrain.create", ["name": "Land", "size": "129"])
        let answer = await b.run("terrain.export", ["terrain": "Land", "mesh": "129", "glb": true])
        #expect(answer.ok, "\(answer.error as Any)")
        let own = temporary(".terrain")
        defer { try? FileManager.default.removeItem(at: own) }
        _ = try Engine.exportCommand(["export", b.file("Assets/Land.terrainproject").path, "--out", own.path, "--mesh", "129", "--glb"])
        let ours = try contents(b.file("Exports/terrain/Land.terrain"))
        #expect(try ours["scene.glb"] != nil && ours == contents(own))
        await b.close()
    }

    /// A project file can link to files beside it. The copy in the project leaves them behind, and says so.
    @Test func linkedFilesAreNamed() async throws {
        let b = try await Bench(), file = b.folder.appending(path: "Linked.\(Studio.projectExtension)"), beside = b.folder.appending(path: "notes.txt")
        try Data("Notes".utf8).write(to: beside)
        var history = try HistoryTimeline(data: Project().encoded(), tool: Studio.cli)
        history.enable()
        try history.link(HistoryReference.make(file: beside, relativeTo: file, kind: "notes", role: "notes"))
        try history.encoded().write(to: file)
        for dry in [true, false] {
            let made = await b.run("terrain.create", ["name": "Copy", "from": .string(file.path)], dry: dry)
            #expect(made.ok && made.warnings.filter { $0.contains("not copied: notes.txt") }.count == 1, "\(made)")
        }
        #expect(await b.run("terrain.create", ["name": "New"]).warnings.allSatisfy { !$0.contains("not copied") })
        await b.close()
    }

    /// The origin file says as much as the one of project.export.
    @Test func exportsSayWhereTheyComeFrom() async throws {
        let b = try await Bench()
        #expect(await b.run("terrain.create", ["name": "One", "size": "65"]).ok)
        let asset = try await b.store.asset("One")
        for format in ["maps", "traversal"] {
            let made = await b.run("terrain.export", ["terrain": "One", "format": .string(format)])
            checkOrigin(made.result["origin"], of: asset, by: TerrainModule.descriptor)
            #expect(made.result["origin"]?["data"] == .object([format: ["units": "m"]]), "\(made)")
        }
        await b.close()
    }

    @Test func dryRunsWriteNothing() async throws {
        let b = try await Bench()
        #expect(await b.run("terrain.create", ["name": "Hills"], dry: true).ok)
        #expect(await b.store.assets().isEmpty)
        _ = await b.run("terrain.create", ["name": "Hills", "size": "65"])
        let before = try b.tree(), bytes = try Data(contentsOf: b.file("Assets/Hills.terrainproject"))
        for (name, input) in [("terrain.set", ["terrain": "Hills", "setting": "rain", "value": "2"]), ("terrain.preview", ["terrain": "Hills"]),
                              ("terrain.export", ["terrain": "Hills"]), ("terrain.train", ["name": "Net"])] as [(String, JSONValue)] {
            let answer = await b.run(name, input, dry: true)
            #expect(answer.ok && answer.outputs.isEmpty && answer.job == nil, "\(name): \(answer.error as Any)")
        }
        #expect(try b.tree() == before)
        #expect(try Data(contentsOf: b.file("Assets/Hills.terrainproject")) == bytes)
        await b.close()
    }

    @Test func badInputIsUsage() async throws {
        let b = try await Bench()
        _ = await b.run("terrain.create", ["name": "Hills", "size": "65"])
        let bad = temporary(".pgm")
        try Data("P5 nothing".utf8).write(to: bad)
        defer { try? FileManager.default.removeItem(at: bad) }
        let cases: [(String, JSONValue, String)] = [
            ("terrain.set", ["terrain": "Hills", "setting": "rain", "value": "900"], "usage.outOfRange"),
            ("terrain.set", ["terrain": "Hills", "setting": "rain", "value": "wet"], "usage.wrongType"),
            ("terrain.set", ["terrain": "Hills", "setting": "iterations", "value": "2.5"], "usage.wrongType"),
            ("terrain.set", ["terrain": "Hills", "setting": "size", "value": "100"], "usage.badChoice"),
            ("terrain.set", ["terrain": "Hills", "setting": "landform", "value": "moon"], "usage.badChoice"),
            ("terrain.set", ["terrain": "Hills", "setting": "colour", "value": "1"], "usage.unknownSetting"),
            ("terrain.set", ["terrain": "Hills", "setting": "stroke.1.radius", "value": "0.1"], "usage.noSuchStroke"),
            ("terrain.set", ["terrain": "Hills", "setting": "scatter.trees.density", "value": "1"], "usage.noSuchLayer"),
            ("terrain.create", ["name": "a/b"], "usage.badName"),
            ("terrain.create", ["name": "New", "heights": .string(bad.path)], "usage.badHeights"),
            ("terrain.create", ["name": "New", "from": .string(bad.path)], "usage.wrongFile"),
            ("terrain.export", ["terrain": "Hills", "format": "obj"], "usage.badChoice"),
            ("terrain.export", ["terrain": "Hills", "format": "maps", "mesh": "65"], "usage.notUsed"),
            ("terrain.export", ["terrain": "Hills", "format": "maps", "glb": true], "usage.notUsed"),
            ("terrain.export", ["terrain": "Hills", "mesh": "257"], "usage.outOfRange"),
            ("terrain.train", ["name": "Net", "network": "small", "steps": 5], "usage.notUsed"),
        ]
        for (name, input, code) in cases {
            let answer = await b.run(name, input)
            #expect(answer.error?.code == code, "\(input)")
            #expect(answer.exitCode == 64)
        }
        #expect(await b.run("terrain.create", ["name": "Hills"]).error?.code == "asset.exists")
        #expect(await b.run("terrain.inspect", ["terrain": "Nothing"]).error?.code == "asset.notFound")
        let outside = await b.run("terrain.create", ["name": "New", "from": .string(examples.appending(path: "Sample.terrainproject").path)], allowRead: [])
        #expect(outside.error?.code == "path.notAllowed")
        await b.close()
    }

    @Test func outsideChangesAreNotOverwritten() async throws {
        let b = try await Bench()
        _ = await b.run("terrain.create", ["name": "Hills"])
        var other = Project()
        other["rain"] = 3
        let path = b.file("Assets/Hills.terrainproject")
        try other.encoded().write(to: path)
        #expect(await b.run("terrain.set", ["terrain": "Hills", "setting": "rain", "value": "0.5"]).error?.code == "asset.changedOutside")
        #expect(try Project.read(Data(contentsOf: path)) == other)
        await b.close()
    }

    @Test func everyExampleOpensChecksAndHasAPicture() async throws {
        let b = try await Bench()
        for path in ["Sample", "Glade", "History", "Water/StillPool", "Landforms/Caldera", "Landforms/Canyon", "Landforms/Highlands", "Landforms/Islands"] {
            let name = URL(filePath: path).lastPathComponent
            let made = await b.run("terrain.create", ["name": .string(name), "from": .string(examples.appending(path: path + ".terrainproject").path)])
            #expect(made.ok, "\(name): \(made.error as Any)")
            let check = await b.run("terrain.check", ["terrain": .string(name)])
            #expect(check.ok && check.warnings.isEmpty && check.result["metrics"]?["Peak"] != nil, "\(name): \(check.error as Any) \(check.warnings)")
            let kind = try #require(TerrainModule.assetKinds.first), url = b.file("Assets/\(name).terrainproject")
            let picture = try #require(try kind.preview(url, 100))
            let image = try #require(CGImageSourceCreateWithData(picture as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
            // Imported heights give a map of 65 samples, which is not enlarged.
            #expect(image.width == image.height && (65...100).contains(image.width))
        }
        var pictures = Set<String>()
        for view in TerrainModule.views {
            let answer = await b.run("terrain.preview", ["terrain": "Glade", "view": .string(view)])
            #expect(answer.ok, "\(view): \(answer.error as Any)")
            if let hash = answer.outputs.first?.sha256 { pictures.insert(hash) }
        }
        #expect(pictures.count == TerrainModule.views.count)
        await b.close()
    }

    // MARK: Training. No test trains the U-Net, because that uses the GPU.

    @Test(arguments: ["unet", "small"]) func trainingWaitsForApproval(_ network: String) async throws {
        let b = try await Bench()
        for allowRead in [nil, []] as [[URL]?] {   // the command line, then an agent
            let asked = await b.run("terrain.train", ["name": "Net", "network": .string(network)], allowRead: allowRead)
            #expect(asked.ok, "\(asked.error as Any)")
            let job = try await b.jobs.job(try #require(asked.job))
            #expect(job.state == .waitingForApproval && job.request.lane == .gpu && job.request.resultKind == "terrain-model")
            #expect(asked.warnings.contains { $0.contains("waits for a person's approval") })
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await b.jobs.jobs().allSatisfy { $0.state == .waitingForApproval })
        #expect(await b.store.assets().isEmpty)
        await b.close()
    }

    @Test func smallNetworkMatchesTheToolsOwnCommand() async throws {
        let folder = temporary(""), own = temporary(".json")
        defer { for url in [folder, own] { try? FileManager.default.removeItem(at: url) } }
        let result = try await TerrainModule.runTraining(jobRun(["name": "Net", "network": "small"], folder))
        let ownReport = try Engine.run(["train", "--out", own.path])
        #expect(try Data(contentsOf: result.file) == Data(contentsOf: own))
        #expect(try result.result["report"] == JSONDecoder().decode(JSONValue.self, from: Data(ownReport.utf8)))
        #expect(result.result["facts"]?["network"] == "small")
        // The tool opens our file.
        #expect(try Engine.run(["compare", result.file.path]) == ownReport)
        #expect(try TerrainModule.modelFacts(own)["parameters"] == 157)
    }

    @Test func aStoppedRunLeavesNothing() async throws {
        let folder = temporary("")
        await #expect(throws: CancellationError.self) { try await TerrainModule.runTraining(jobRun(["name": "Net", "network": "unet", "steps": 64], folder) { true }) }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    /// The tool adds optional fields without a new version number, so a file of a newer version opens here. Saving it must not drop them.
    @Test func fieldsOfANewerVersionAreNotDropped() async throws {
        let files = samples(in: examples, Studio.projectExtension)
        var levels = Set<String>()
        for file in files {
            levels.formUnion(try checkUnknownFields(in: TerrainFile(file).history.current, file.lastPathComponent) { try Project.read($0).encoded() })
        }
        #expect(files.count >= 4 && levels.contains("") && levels.count >= 2, "\(files.count) files, \(levels.sorted())")

        let b = try await Bench()
        let newer = b.folder.appending(path: "Newer.\(Studio.projectExtension)")
        try JSONDecoder().decode(JSONValue.self, from: Project().encoded()).adding("addedLater", ["amount": 0.5]).data().write(to: newer)
        #expect(await b.run("terrain.create", ["name": "Newer", "from": .string(newer.path)], allowRead: [newer]).ok)
        let stored = b.file("Assets/Newer.\(Studio.projectExtension)")
        #expect(try Data(contentsOf: stored) == Data(contentsOf: newer))
        for dry in [true, false] {
            let error = await b.run("terrain.set", ["terrain": "Newer", "setting": "seed", "value": "77"], dry: dry).error
            #expect(error?.code == "asset.newerVersion" && error?.message.contains("addedLater") == true, "\(error as Any)")
        }
        #expect(try Data(contentsOf: stored) == Data(contentsOf: newer))
        await b.close()
    }

    @Test func aFinishedModelStaysWhenAStopComesLate() async throws {
        let folder = temporary("")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Net.terrainmodel")
        let result = try await TerrainModule.runTraining(jobRun(["name": "Net", "network": "small"], folder) { FileManager.default.fileExists(atPath: file.path) })
        #expect(result.file.lastPathComponent == file.lastPathComponent && result.result["facts"]?["network"] == "small" && result.result["report"] != .null)
    }

    @Test func modelFilesAreChecked() throws {
        let file = temporary(".terrainmodel")
        defer { try? FileManager.default.removeItem(at: file) }
        func write(kernels: Int, value: Float) throws {
            let kernel = withUnsafeBytes(of: value) { Data($0) }.base64EncodedString()
            try JSONValue.object(["version": 1, "losses": [0.5, 0.25], "kernels": .array(Array(repeating: .string(kernel), count: kernels))]).data().write(to: file)
        }
        try write(kernels: 15, value: 0.5)
        #expect(try TerrainModule.modelFacts(file) == ["network": "unet", "parameters": 15, "steps": 2, "lastLoss": 0.25])
        for (kernels, value) in [(14, 0.5), (15, 200), (15, .nan)] as [(Int, Float)] {
            try write(kernels: kernels, value: value)
            #expect(throws: CommandError.self) { try TerrainModule.modelFacts(file) }
        }
    }

    private func jobRun(_ input: JSONValue, _ output: URL, isStopping: @escaping @Sendable () -> Bool = { false }) -> JobRun {
        JobRun(request: JobRequest(command: "terrain.train", input: input, lane: .gpu, caller: .hand, sources: [], timeLimit: 300, diskEstimate: 0,
                                   resultName: "Net", resultKind: "terrain-model", tool: "terrain"),
               sources: [:], output: output, report: { _, _, _ in }, log: { _ in }, isStopping: isStopping)
    }
}
