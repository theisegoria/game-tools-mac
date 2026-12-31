import Foundation
import GTCore
import ImageIO
import Testing
import VoxelOctreeBakerKit
@testable import VoxelModule

@Suite(.serialized) struct VoxelModuleTests {
    @Test func commandListIsSound() {
        let registry = CommandRegistry(modules: [VoxelModule.self])
        #expect(registry.problems(plainText: ["voxel.export.profile", "voxel.export.name"]) == [])
        #expect(registry.commands.map(\.name) == ["voxel.bake", "voxel.check", "voxel.create", "voxel.export", "voxel.inspect", "voxel.preview", "voxel.set"])
        #expect(VoxelModule.jobRunners.map(\.command) == ["voxel.bake"])
        #expect(VoxelModule.descriptor.toolVersion == Studio.version)
    }

    @Test func createSetUndo() async throws {
        let b = try await Bench()
        let made = try await b.ok("voxel.create", ["name": "Arch"])
        let path = b.file("Assets/Arch.svoproject"), original = try Data(contentsOf: path)
        #expect(try made.outputs == [OutputFile(path: "Assets/Arch.svoproject", size: original.count, sha256: FileHash.sha256(of: path))])
        for (setting, value) in [("cell", "8"), ("clip", "0.5"), ("gap", "0.1"), ("scale", "2"), ("fit", "true"), ("fit", "false"), ("solid", "true"), ("shellParity", "true"),
                                 ("metal", "true"), ("partitioned", "true"), ("solid", "false")] {
            let answer = try await b.ok("voxel.set", ["voxel": "Arch", "setting": .string(setting), "value": .string(value)])
            #expect(answer.result["changed"] == true, "\(setting)")
        }
        let project = try Project.read(Data(contentsOf: path))
        #expect(project["cell"] == 8 && project["scale"] == 2 && project["fit"] == 0 && project.metal == true && project.partitioned == true && project.solid != true)
        let same = try await b.ok("voxel.set", ["voxel": "Arch", "setting": "cell", "value": "8"])
        #expect(same.result["changed"] == false && same.outputs.isEmpty)
        let changed = try Data(contentsOf: path)
        #expect(try await b.project.undo() != nil)
        #expect(try Data(contentsOf: path) != changed)
        #expect(try await b.project.redo() != nil)
        #expect(try Data(contentsOf: path) == changed)
        for _ in 0..<11 { _ = try await b.project.undo() }
        #expect(try Data(contentsOf: path) == original)
        await b.project.close()
    }

    @Test func filesOpenBothWays() async throws {
        let b = try await Bench()
        // The tool's files, unchanged, with their history.
        for name in ["History", "StrokeReview", "Sample"] {
            let source = examples.appending(path: "\(name).svoproject"), path = b.file("Assets/\(name).svoproject")
            _ = try await b.ok("voxel.create", ["name": .string(name), "from": .string(source.path)])
            #expect(try Data(contentsOf: path) == Data(contentsOf: source))
            _ = try await b.ok("voxel.check", ["voxel": .string(name)])
        }
        let path = b.file("Assets/History.svoproject")
        let before = try HistoryTimeline(data: Data(contentsOf: path), tool: Studio.cli)
        _ = try await b.ok("voxel.set", ["voxel": "History", "setting": "cell", "value": "13"])
        // Our file, read by the tool's library and by its own command line.
        var after = try HistoryTimeline(data: Data(contentsOf: path), tool: Studio.cli)
        try after.verify()
        #expect(after.enrolled && after.undoName == "Set cell" && after.cursor == before.cursor + 1)
        try after.undo()
        #expect(after.current == before.current)
        let baked = b.folder.appending(path: "History.svo")
        _ = try Engine.run(["bake", path.path, "--out", baked.path])
        #expect(try Engine.run(["inspect", baked.path, "--json"]).contains("\"voxel_size_m\""))
        await b.project.close()
    }

    @Test func importsMatchTheToolsOwn() async throws {
        let b = try await Bench()
        for (file, bricks) in [("Cube.obj", false), ("Weave.gltf", false), ("Crater.terrain", false), ("Hollow.terrain", true)] {
            let name = file.replacingOccurrences(of: ".", with: " ")
            let made = try await b.ok("voxel.create", ["name": .string(name), "mesh": .string(example(file)), "distanceBricks": .bool(bricks)])
            var theirs = try Engine.importing(examples.appending(path: file), into: Project(), distanceBricks: bricks)
            theirs.name = name
            #expect(try VoxelFile(b.file("Assets/\(name).svoproject")).project == theirs, "\(file)")
            #expect(made.result["facts"]?["source"]?.stringValue == (bricks ? "distance bricks" : file.hasSuffix("terrain") ? "terrain" : "mesh"))
        }
        // Terrain is not baked just to look at it.
        #expect(await b.run("voxel.preview", ["voxel": "Crater terrain"]).error?.code == "usage.needsBake")
        #expect(try await b.ok("voxel.check", ["voxel": "Crater terrain"]).warnings.contains { $0.contains("baked") })

        let own = b.folder.appending(path: "own.svoproject")
        try Engine.importRecipe(examples.appending(path: "Nested.svobake"), to: own)
        _ = try await b.ok("voxel.create", ["name": "Recipe", "from": .string(example("Nested.svobake"))])
        #expect(try VoxelFile(b.file("Assets/Recipe.svoproject")).project == VoxelFile(own).project)

        let scan = try await b.ok("voxel.create", ["name": "Scan", "mesh": .string(example("Block.voxelscan"))])
        #expect(scan.warnings.contains { $0.contains("no link") })
        let copy = b.folder.appending(path: "Block.voxelscan"), linked = b.folder.appending(path: "scan.svoproject")
        try FileManager.default.copyItem(at: examples.appending(path: "Block.voxelscan"), to: copy)
        try Engine.importScan(copy, to: linked)
        var theirs = try VoxelFile(linked).project
        theirs.name = "Scan"
        #expect(try VoxelFile(b.file("Assets/Scan.svoproject")).project == theirs)
        await b.project.close()
    }

    @Test func editsMatchTheToolsOwn() async throws {
        let b = try await Bench()
        try await b.cube(solid: true)
        let edits = ["cut,0,0.5,0,0.3", "add-box,0.5,1,0,0.25,slate", "paint-capsule,0,0,0,0,1,0,0.3,chalk", "roughness,0,0,0,0.5,40", "cut-capsule,0,0,0,1,1,1,0.1"]
        for edit in edits { _ = try await b.ok("voxel.set", ["voxel": "Cube", "setting": "edit.add", "value": .string(edit)]) }
        // The tool's own command line, with the same words.
        let recipe = b.folder.appending(path: "Cube.svobake"), own = b.folder.appending(path: "own.svoproject")
        try FileManager.default.copyItem(at: examples.appending(path: "Cube.obj"), to: b.folder.appending(path: "Cube.obj"))
        _ = try Engine.run(["recipe", b.folder.appending(path: "Cube.obj").path, "--cell-cm", "25", "--solid"] + edits.flatMap { ["--edit", $0] } + ["--out", recipe.path])
        try Engine.importRecipe(recipe, to: own)
        let path = b.file("Assets/Cube.svoproject")
        #expect(try VoxelFile(path).project.edits == VoxelFile(own).project.edits)
        #expect(try VoxelFile(path).project.edits?.count == 5)
        let fewer = try await b.ok("voxel.set", ["voxel": "Cube", "setting": "edit.remove", "value": "1"])
        #expect(fewer.result["before"]?.intValue == 5)
        #expect(try VoxelFile(path).project.edits?.first?.operation.rawValue == "add-box")
        await b.project.close()
    }

    @Test func poseOnlyForAnimatedMeshes() async throws {
        let b = try await Bench()
        _ = try await b.ok("voxel.create", ["name": "Weave", "mesh": .string(example("Weave.gltf"))])
        try await b.cube()
        #expect(await b.run("voxel.set", ["voxel": "Cube", "setting": "pose", "value": "0:0.5"]).error?.code == "usage.notUsed")
        // Weave has no clip 40, and the tool's own reader says so.
        let answer = await b.run("voxel.set", ["voxel": "Weave", "setting": "pose", "value": "40:0.5"])
        if answer.ok { #expect(await b.run("voxel.check", ["voxel": "Weave"]).ok == false) } else { #expect(answer.error?.code == "voxel.invalid") }
        await b.project.close()
    }

    @Test func dryRunsWriteNothing() async throws {
        let b = try await Bench()
        #expect(await b.run("voxel.create", ["name": "Arch"], dry: true).ok)
        #expect(await b.project.assets().isEmpty)
        try await b.cube()
        let before = try tree(b.project.root)
        for (name, input) in [("voxel.set", ["voxel": "Cube", "setting": "cell", "value": "30"]), ("voxel.preview", ["voxel": "Cube"]),
                              ("voxel.bake", ["voxel": "Cube"])] as [(String, JSONValue)] {
            let answer = await b.run(name, input, dry: true)
            #expect(answer.ok && answer.outputs.isEmpty, "\(name): \(answer.error as Any)")
        }
        #expect(try tree(b.project.root) == before)
        #expect(await b.jobs.asked.isEmpty)
        await b.project.close()
    }

    @Test func badInputIsUsage() async throws {
        let b = try await Bench()
        try await b.cube()
        _ = try await b.ok("voxel.create", ["name": "Land", "mesh": .string(example("Crater.terrain"))])
        let bad = b.folder.appending(path: "bad.gltf")
        try Data("{}".utf8).write(to: bad)
        func set(_ setting: String, _ value: String, _ asset: String = "Cube") -> JSONValue { ["voxel": .string(asset), "setting": .string(setting), "value": .string(value)] }
        let cases: [(String, JSONValue, String)] = [
            ("voxel.set", set("cell", "900"), "usage.outOfRange"), ("voxel.set", set("cell", "nan"), "usage.wrongType"),
            ("voxel.set", set("solid", "yes"), "usage.wrongType"), ("voxel.set", set("colour", "1"), "usage.unknownSetting"),
            ("voxel.set", set("edit.add", "melt,0,0,0,1"), "usage.badEdit"), ("voxel.set", set("edit.add", "cut,0,0,1"), "usage.badEdit"),
            ("voxel.set", set("edit.add", "cut,0,0,0,-1"), "usage.badEdit"), ("voxel.set", set("edit.add", "roughness,0,0,0,1,300"), "usage.badEdit"),
            ("voxel.set", set("edit.remove", "1"), "usage.noSuchEdit"), ("voxel.set", set("solid", "true", "Land"), "usage.notUsed"),
            ("voxel.set", set("edit.add", "cut,0,0,0,1", "Land"), "usage.notUsed"),
            ("voxel.create", ["name": "a/b"], "usage.badName"), ("voxel.create", ["name": "New", "mesh": .string(bad.path)], "usage.badMesh"),
            ("voxel.create", ["name": "New", "from": .string(bad.path)], "usage.wrongFile"),
            ("voxel.create", ["name": "New", "from": .string(example("Sample.svoproject")), "mesh": .string(example("Cube.obj"))], "usage.notUsed"),
            ("voxel.create", ["name": "New", "distanceBricks": true], "usage.notUsed"), ("voxel.create", ["name": "Cube"], "asset.exists"),
            ("voxel.bake", ["voxel": "Cube", "previous": "Cube"], "usage.notUsed"), ("voxel.export", ["bake": "Cube"], "usage.wrongKind"),
        ]
        for (name, input, code) in cases {
            let answer = await b.run(name, input)
            #expect(answer.error?.code == code, "\(name) \(input): \(answer.error as Any)")
        }
        #expect(await b.jobs.asked.isEmpty)
        await b.project.close()
    }

    @Test func previewsShowTheMesh() async throws {
        let b = try await Bench()
        _ = try await b.ok("voxel.create", ["name": "Arch", "cell": 8])
        for view in VoxelModule.views {
            let made = try await b.ok("voxel.preview", ["voxel": "Arch", "view": .string(view), "maxPixel": 256])
            let output = try #require(made.outputs.first)
            #expect(try colors(b.file(output.path), side: 256) > 3, "\(view)")
            try keep(b.file(output.path), view)
        }
        await b.project.close()
    }

    // MARK: Baking, a second or less each

    @Test func bakesAndExportsMatchTheToolsOwn() async throws {
        let b = try await Bench()
        try await b.cube(solid: true)
        let source = b.file("Assets/Cube.svoproject").path, own = b.folder.appending(path: "own")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        func theirs(_ name: String) -> String { own.appending(path: name).path }
        func same(_ path: String, _ name: String) throws {
            #expect(try Data(contentsOf: b.file(path)) == Data(contentsOf: own.appending(path: name)), "\(path)")
        }

        let asked = try await b.ok("voxel.bake", ["voxel": "Cube", "name": "Plain"])
        #expect(asked.job == 1 && (asked.result["cells"]?.intValue ?? 0) > 0)
        #expect(await b.jobs.asked[0].lane == .cpu)
        #expect(await b.project.assets().count == 1, "a bake is a job, not part of the command")
        let seen = Reports()
        let plain = try await b.bake(["voxel": "Cube", "name": "Plain"], seen: seen)
        #expect(plain.asset.kind == "voxelbake" && seen.progress == seen.progress.sorted() && seen.progress.last == 1)
        _ = try Engine.run(["bake", source, "--out", theirs("Plain.svo")])
        #expect(try Data(contentsOf: plain.url) == Data(contentsOf: own.appending(path: "Plain.svo")))
        _ = try await b.ok("voxel.export", ["bake": "Plain"])
        try same("Exports/voxel/Plain.svo", "Plain.svo")
        #expect(await b.run("voxel.export", ["bake": "Plain"]).error?.code == "export.exists")
        #expect(await b.run("voxel.export", ["bake": "Plain", "format": "occluders"]).error?.code == "voxel.cannotExport")

        // A stream, and the next one after an edit.
        let first = try await b.bake(["voxel": "Cube", "name": "First", "format": "stream"])
        _ = try Engine.run(["stream", source, "--out", theirs("First.svo")])
        #expect(try Data(contentsOf: first.url) == Data(contentsOf: own.appending(path: "First.svo")))
        _ = try await b.ok("voxel.set", ["voxel": "Cube", "setting": "edit.add", "value": "cut,0,0.5,0,0.4"])
        let second = try await b.bake(["voxel": "Cube", "name": "Second", "format": "stream", "previous": "First"])
        _ = try Engine.run(["stream", source, "--previous", theirs("First.svo"), "--out", theirs("Second.svo")])
        #expect(try Data(contentsOf: second.url) == Data(contentsOf: own.appending(path: "Second.svo")))
        let facts = try await b.ok("voxel.inspect", ["voxel": "Second"]).result["facts"]
        #expect(facts?["generation"]?.intValue == 2 && facts?["solid"] == true, "\(facts as Any)")
        #expect(second.asset.origin?.sources.map(\.role) == ["voxel", "previous"])
        _ = try await b.ok("voxel.check", ["voxel": "Second"])

        // Every format, beside the tool's command line with the same options.
        let exports: [(JSONValue, [String], [String])] = [
            (["format": "flat"], ["flatten", "First.svo"], ["Out.flat.svo"]),
            (["format": "occluders"], ["occluders", "First.svo"], ["Out.svoocc", "Out.gltf"]),
            (["format": "occluders", "cap": 4], ["occluders", "First.svo", "--cap", "4"], ["Out.svoocc", "Out.gltf"]),
            (["format": "density", "factor": 2], ["density", "First.svo", "--factor", "2"], ["Out.svodensity"]),
            (["format": "density", "occupancy": true], ["density", "First.svo", "--occupancy"], ["Out.svodensity"]),
            (["format": "farfield"], ["farfield", "First.svo"], ["Out.svofar"]),
            (["format": "farfield", "level": 1, "merge": true], ["farfield", "First.svo", "--level", "1", "--merge"], ["Out.svofar"]),
        ]
        for (n, (options, words, files)) in exports.enumerated() {
            guard case .object(var input) = options else { continue }
            input["bake"] = "First"; input["name"] = "Out"; input["profile"] = .string("p\(n)")
            let made = try await b.ok("voxel.export", .object(input))
            #expect(made.outputs.count == files.count + 1)
            let folder = own.appending(path: "p\(n)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            _ = try Engine.run([words[0], theirs(words[1])] + words.dropFirst(2) + ["--out", folder.appending(path: files[0]).path])
            for file in files { try same("Exports/p\(n)/\(file)", "p\(n)/\(file)") }
        }

        for name in ["Plain", "Second"] {
            let made = try await b.ok("voxel.preview", ["voxel": .string(name), "maxPixel": 128])
            #expect(try colors(b.file(#require(made.outputs.first).path), side: 128) > 5)
            try keep(b.file(made.outputs[0].path), "bake-\(name)")
        }
        #expect(await b.run("voxel.preview", ["voxel": "Plain", "view": "depth"]).error?.code == "usage.notUsed")

        // project.export with the profiles that ship.
        let shipped = try await b.ok("project.export", ["profile": "generic"])
        #expect(shipped.outputs.contains { $0.path.hasSuffix("/Plain.svo") }, "\(shipped.outputs.map(\.path))")
        let blender = try await b.ok("project.export", ["profile": "blender"])
        let mesh = try #require(blender.outputs.first { $0.path.hasSuffix("/Cube.obj") })
        #expect(try Data(contentsOf: b.file(mesh.path)) == Data(contentsOf: examples.appending(path: "Cube.obj")))
        await b.project.close()
    }

    @Test func projectExportWritesEveryFormat() async throws {
        let b = try await Bench()
        try await b.cube(solid: true)
        _ = try await b.ok("voxel.create", ["name": "Arch"])
        _ = try await b.bake(["voxel": "Cube", "name": "Flat"])
        _ = try await b.bake(["voxel": "Cube", "name": "Stream", "format": "stream"])
        try FileManager.default.createDirectory(at: b.file("Profiles"), withIntermediateDirectories: true)
        let profile: JSONValue = ["name": "all", "upAxis": "z", "units": "cm", "normalY": "+y", "layout": "{name}",
                                  "formats": ["voxel": ["source", "mesh"], "voxelbake": .array((["source"] + VoxelModule.formats).map(JSONValue.string))]]
        try profile.data().write(to: b.file("Profiles/all.json"))
        let made = try await b.ok("project.export", ["profile": "all"])
        let files = Set(made.outputs.map { $0.path.split(separator: "/").suffix(2).joined(separator: "/") })
        for file in ["Cube/Cube.obj", "Flat/Flat.svo", "Flat/Flat.svofar", "Stream/Stream.svo", "Stream/Stream.flat.svo", "Stream/Stream.svoocc",
                     "Stream/Stream.gltf", "Stream/Stream.svodensity", "Stream/Stream.svofar"] {
            #expect(files.contains(file), "\(file) in \(files.sorted())")
        }
        for words in ["Arch: it holds no mesh file", "Flat: it is not a solid stream", "asks for units cm, upAxis z", "cull"] {
            #expect(made.warnings.contains { $0.contains(words) }, "\(words): \(made.warnings)")
        }
        await b.project.close()
    }

    @Test func metalWaitsForAPerson() async throws {
        let b = try await Bench()
        try await b.cube()
        _ = try await b.ok("voxel.set", ["voxel": "Cube", "setting": "metal", "value": "true"])
        let asked = try await b.ok("voxel.bake", ["voxel": "Cube"])
        #expect(asked.warnings.contains { $0.contains("approval") } && asked.result["lane"] == "gpu")
        #expect(await b.jobs.asked[0].lane == .gpu)
        await b.project.close()
    }

    /// A name only has to be unique within one kind, so a bake is called like its project.
    @Test func aBakeMayHaveTheNameOfItsProject() async throws {
        let b = try await Bench()
        try await b.cube()
        let (bake, _) = try await b.bake(["voxel": "Cube"])
        #expect(bake.name == "Cube")
        let project = try #require(await b.project.assets().first { $0.kind == VoxelModule.kindID })
        // Where only one of the two fits, the name is enough. Where both do, it means the project, as before there was a bake.
        #expect(try await b.ok("voxel.export", ["bake": "Cube"]).outputs.contains { $0.path.hasSuffix("Cube.svo") })
        #expect(try await b.ok("voxel.inspect", ["voxel": "Cube"]).result["asset"]?.stringValue == project.id)
        #expect(try await b.ok("voxel.inspect", ["voxel": .string(bake.id)]).result["asset"]?.stringValue == bake.id)
        _ = try await b.ok("voxel.set", ["voxel": "Cube", "setting": "cell", "value": "20"])
        // Nobody waits for a bake that would then get another name.
        #expect(await b.run("voxel.bake", ["voxel": "Cube"]).error?.code == "asset.exists")
        #expect(await b.run("voxel.bake", ["voxel": "Cube", "name": "cube"]).error?.code == "asset.exists")
        _ = try await b.ok("voxel.bake", ["voxel": "Cube", "name": "Cube fine"])
        await b.project.close()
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
            let made = await b.run("voxel.create", ["name": "Copy", "from": .string(file.path)], dry: dry)
            #expect(made.ok && made.warnings.filter { $0.contains("not copied: notes.txt") }.count == 1, "\(made)")
        }
        #expect(await b.run("voxel.create", ["name": "New"]).warnings.allSatisfy { !$0.contains("not copied") })
        await b.project.close()
    }

    /// What a person says about their file when they make the asset stays with it through changes, bakes and exports.
    @Test func theOriginKeepsWhoseContentItIs() async throws {
        let b = try await Bench()
        _ = try await b.ok("voxel.create", ["name": "Cube", "mesh": .string(example("Cube.obj")), "license": "Shop terms", "commercialUse": "no"])
        _ = try await b.ok("voxel.set", ["voxel": "Cube", "setting": "cell", "value": "20"])
        _ = try await b.bake(["voxel": "Cube", "name": "Baked"])
        _ = try await b.ok("voxel.export", ["bake": "Baked", "format": "svo"])
        func note(_ path: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: b.file("Exports/\(path)"))) }
        let single = try note("voxel/Baked.svo.origin.json"), expected: JSONValue = [["part": "mesh", "license": "Shop terms"]]
        #expect(single["commercialUse"] == "no" && single["licenses"] == expected, "\(single)")
        // It also says what it was made from, in which state it is, and what else the tool brings along.
        #expect(single["sources"]?.arrayValue?.map { $0["name"] ?? .null } == ["Baked", "Cube"] && single["sources"]?.arrayValue?.last?["role"] == "voxel")
        #expect(single["state"] == "current" && single["madeBy"]?["command"] == "voxel.bake" && single["madeBy"]?["settings"]?["format"] == "svo")
        #expect(single["tool"]?["notes"] == .array(VoxelModule.descriptor.licenseNotes.map(JSONValue.string)))
        #expect(try await b.ok("project.export", ["profile": "generic"]).ok)
        #expect(try note("generic/Export/voxelbake/Baked/origin.json")["commercialUse"] == "no")
        // Nothing is made up when nobody said anything.
        try await b.cube("Quiet")
        _ = try await b.bake(["voxel": "Quiet", "name": "Quiet"])
        _ = try await b.ok("voxel.export", ["bake": "Quiet", "format": "svo"])
        #expect(try note("voxel/Quiet.svo.origin.json")["commercialUse"] == "unknown" && note("voxel/Quiet.svo.origin.json")["licenses"] == [])
        await b.project.close()
    }

    /// The tool adds optional fields without a new version number, so a file of a newer version opens here. Saving it must not drop them.
    @Test func fieldsOfANewerVersionAreNotDropped() async throws {
        let files = samples(in: examples, Studio.projectExtension)
        var levels = Set<String>()
        for file in files {
            levels.formUnion(try checkUnknownFields(in: VoxelFile(file).history.current, file.lastPathComponent) { try Project.read($0).encoded() })
        }
        #expect(files.count >= 3 && levels.contains("") && levels.count >= 2, "\(files.count) files, \(levels.sorted())")

        let b = try await Bench()
        let newer = b.folder.appending(path: "Newer.\(Studio.projectExtension)")
        try JSONDecoder().decode(JSONValue.self, from: Project().encoded()).adding("addedLater", ["amount": 0.5]).data().write(to: newer)
        _ = try await b.ok("voxel.create", ["name": "Newer", "from": .string(newer.path)])
        let stored = b.file("Assets/Newer.\(Studio.projectExtension)")
        #expect(try Data(contentsOf: stored) == Data(contentsOf: newer))
        for dry in [true, false] {
            let error = await b.run("voxel.set", ["voxel": "Newer", "setting": "cell", "value": "7"], dry: dry).error
            #expect(error?.code == "asset.newerVersion" && error?.message.contains("addedLater") == true, "\(error as Any)")
        }
        #expect(try Data(contentsOf: stored) == Data(contentsOf: newer))
        await b.project.close()
    }

    @Test(arguments: ["svo", "stream"]) func aFinishedBakeStaysWhenAStopComesLate(_ format: String) async throws {
        let b = try await Bench()
        try await b.cube()
        _ = try await b.ok("voxel.bake", ["voxel": "Cube", "format": .string(format)])
        let request = await b.jobs.asked[0], ending = Engine.outputExtension
        let whole = try await b.work(request), late = try await b.work(request, once: "Cube.\(ending)", stop: true)
        #expect(try Data(contentsOf: late.file) == Data(contentsOf: whole.file))
        #expect(late.result["facts"] == whole.result["facts"] && late.result["facts"] != nil)
        await b.project.close()
    }

    @Test func stoppingLeavesNoBake() async throws {
        let b = try await Bench()
        try await b.cube()
        _ = try await b.ok("voxel.bake", ["voxel": "Cube"])
        let request = await b.jobs.asked[0]
        await #expect(throws: CancellationError.self) { _ = try await b.work(request, stopAfter: 0) }
        #expect(await b.project.assets().count == 1)
        await b.project.close()
    }

    /// The whole way: ask, a process of its own, and the result in the project.
    @Test func worksInAWorkerProcess() async throws {
        let b = try await Bench()
        try await b.cube()
        let worker = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appending(path: "VoxelTestWorker")
        let center = JobCenter(projectRoot: b.project.root, workerExecutable: worker)
        let asked = await b.run("voxel.bake", ["voxel": "Cube", "name": "Baked"], jobs: center)
        let id = try #require(asked.job, "\(asked.error as Any)")
        var status = try await center.job(id)
        #expect(status.state != .waitingForApproval)
        for _ in 0..<300 where !status.state.isFinished {
            try await Task.sleep(for: .milliseconds(200))
            status = try await center.job(id)
        }
        #expect(status.state == .done, "\(status.log)")
        let added = try await center.settle(into: b.project)
        #expect(added.map(\.name) == ["Baked"])
        let own = b.folder.appending(path: "own.svo")
        _ = try Engine.run(["bake", b.file("Assets/Cube.svoproject").path, "--out", own.path])
        #expect(try Data(contentsOf: b.project.url(of: #require(added.first))) == Data(contentsOf: own))
        await b.project.close()
    }
}

private final class Marker {}

/// How many different colors a square PNG has.
private func colors(_ url: URL, side: Int) throws -> Int {
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(image.width == side && image.height == side)
    let data = try #require(image.dataProvider?.data as Data?), step = image.bitsPerPixel / 8
    var seen = Set<Data>()
    for y in 0..<side { for x in 0..<side { let at = y * image.bytesPerRow + x * step; seen.insert(data[at..<at + 3]) } }
    return seen.count
}

/// Set GT_PICTURE_DIR to look at the pictures.
private func keep(_ url: URL, _ name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["GT_PICTURE_DIR"] else { return }
    try Data(contentsOf: url).write(to: URL(fileURLWithPath: folder).appending(path: "voxel-\(name).png"))
}
