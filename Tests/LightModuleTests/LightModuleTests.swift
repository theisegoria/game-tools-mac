import Foundation
import GTCore
import ImageIO
import NeuralLightStudioKit
import Testing
@testable import LightModule

@Suite(.serialized) struct LightModuleTests {
    @Test func commandListIsSound() {
        let registry = CommandRegistry(modules: [LightModule.self])
        #expect(registry.problems(plainText: ["light.export.profile", "light.export.name"]) == [])
        #expect(registry.commands.map(\.name) == ["light.bake", "light.check", "light.create", "light.export", "light.inspect", "light.preview", "light.set"])
        #expect(LightModule.jobRunners.map(\.command) == ["light.bake"])
        #expect(LightModule.descriptor.toolVersion == Studio.version)
    }

    @Test func createSetUndo() async throws {
        let b = try await Bench()
        let made = try await b.ok("light.create", ["name": "Room"])
        let path = b.file("Assets/Room.nlightproject"), original = try Data(contentsOf: path)
        #expect(try made.outputs == [OutputFile(path: "Assets/Room.nlightproject", size: original.count, sha256: FileHash.sha256(of: path))])

        let set = try await b.ok("light.set", ["light": "Room", "setting": "exposure", "value": "0.5"])
        #expect(set.result["changed"] == true && set.result["needsBake"] == false)
        #expect(try Project.read(Data(contentsOf: path))["exposure"] == 0.5)
        #expect(try await b.project.undo() != nil)
        #expect(try Data(contentsOf: path) == original)
        #expect(try await b.project.redo() != nil)
        #expect(try Data(contentsOf: path) != original)

        for (setting, value, bake) in [("lamp0", "2.5", false), ("lamp1.name", "Window", false), ("rays", "16", true), ("warm", "0.4", false), ("lamp1.name", "", false)] {
            let answer = try await b.ok("light.set", ["light": "Room", "setting": .string(setting), "value": .string(value)])
            #expect(answer.result["changed"] == true && answer.result["needsBake"] == .bool(bake), "\(setting)")
        }
        let same = try await b.ok("light.set", ["light": "Room", "setting": "rays", "value": "16"])
        #expect(same.result["changed"] == false && same.outputs.isEmpty)
        let facts = try await b.ok("light.inspect", ["light": "Room"]).result["facts"]
        #expect(facts?["controls"]?["rays"]?.doubleValue == 16)
        guard case .array(let layers)? = facts?["layers"] else { Issue.record("no layers"); return }
        #expect(layers.first?["gain"]?.doubleValue == 2.5)
        await b.project.close()
    }

    @Test func filesOpenBothWays() async throws {
        let b = try await Bench()
        // The tool's file, unchanged, with its history.
        let source = examples.appending(path: "History.nlightproject")
        _ = try await b.ok("light.create", ["name": "Old", "from": .string(source.path)])
        let path = b.file("Assets/Old.nlightproject")
        #expect(try Data(contentsOf: path) == Data(contentsOf: source))
        let before = try HistoryTimeline(data: Data(contentsOf: path), tool: Studio.cli)
        _ = try await b.ok("light.set", ["light": "Old", "setting": "exposure", "value": "0.25"])
        // Our file, read by the tool's library and changed by its own command line.
        var after = try HistoryTimeline(data: Data(contentsOf: path), tool: Studio.cli)
        try after.verify()
        #expect(after.enrolled && after.undoName == "Set exposure" && after.cursor == before.cursor + 1)
        try after.undo()
        #expect(after.current == before.current)
        _ = try await b.ok("light.check", ["light": "Old"])

        // Every project the tool ships.
        for name in ["Sample", "Shutters", "Screen", "ScreenRig", "Gallery"] {
            _ = try await b.ok("light.create", ["name": .string(name), "from": .string(examples.appending(path: "\(name).nlightproject").path)])
            let check = try await b.ok("light.check", ["light": .string(name)])
            #expect((check.result["samples"]?.intValue ?? 0) > 0)
        }
        await b.project.close()
    }

    @Test func importMatchesTheToolsOwn() async throws {
        let b = try await Bench()
        let scene = try litGallery(in: b.folder), own = b.folder.appending(path: "own.nlightproject")
        _ = try await b.ok("light.create", ["name": "Scene", "scene": .string(scene.path)])
        _ = try Engine.run(["import", scene.path, "--out", own.path])
        let ours = try Project.read(Data(contentsOf: b.file("Assets/Scene.nlightproject"))), theirs = try Project.read(Data(contentsOf: own))
        #expect(ours.input == theirs.input && ours.inputName == theirs.inputName && ours.values == theirs.values && ours.name == theirs.name,
                "\(ours.name) \(theirs.name) \(ours.inputName ?? "-") \(theirs.inputName ?? "-")")
        let lit = try await b.ok("light.create", ["name": "Lit", "scene": .string(scene.path), "sceneLights": true])
        let project = try LightFile(b.file("Assets/Lit.nlightproject")).project
        var expected = theirs
        try expected.setLights(Project.sceneLights(gltf: Data(contentsOf: scene)).lights)
        #expect(project == expected && project.lights?.count == 4, "\(lit.warnings)")
        await b.project.close()
    }

    @Test func dryRunsWriteNothing() async throws {
        let b = try await Bench()
        #expect(await b.run("light.create", ["name": "Room"], dry: true).ok)
        #expect(await b.project.assets().isEmpty)
        try await b.small()
        let before = try tree(b.project.root)
        for (name, input) in [("light.set", ["light": "Room", "setting": "exposure", "value": "1"]), ("light.preview", ["light": "Room"]),
                              ("light.bake", ["light": "Room"])] as [(String, JSONValue)] {
            let answer = await b.run(name, input, dry: true)
            #expect(answer.ok && answer.outputs.isEmpty, "\(name): \(answer.error as Any)")
        }
        #expect(try tree(b.project.root) == before)
        #expect(await b.jobs.asked.isEmpty)
        await b.project.close()
    }

    @Test func badInputIsUsage() async throws {
        let b = try await Bench()
        try await b.small()
        let bad = b.folder.appending(path: "bad.gltf")
        try Data("{}".utf8).write(to: bad)
        let cases: [(String, JSONValue, String)] = [
            ("light.set", ["light": "Room", "setting": "rays", "value": "9000"], "usage.outOfRange"),
            ("light.preview", ["light": "Room", "maxPixel": 2048], "usage.outOfRange"),   // as in the other tools
            ("light.set", ["light": "Room", "setting": "rays", "value": "16.5"], "usage.wrongType"),
            ("light.set", ["light": "Room", "setting": "rays", "value": "nan"], "usage.wrongType"),
            ("light.set", ["light": "Room", "setting": "colour", "value": "1"], "usage.unknownSetting"),
            ("light.set", ["light": "Room", "setting": "lamp01", "value": "1"], "usage.unknownSetting"),
            ("light.set", ["light": "Room", "setting": "lamp31", "value": "1"], "usage.noSuchLayer"),
            ("light.set", ["light": "Room", "setting": "lamp0", "value": "4"], "usage.outOfRange"),
            ("light.create", ["name": "a/b"], "usage.badName"),
            ("light.create", ["name": "New", "scene": .string(bad.path)], "usage.badScene"),
            ("light.create", ["name": "New", "from": .string(bad.path)], "usage.wrongFile"),
            ("light.create", ["name": "New", "sceneLights": true], "usage.notUsed"),
            ("light.create", ["name": "Room"], "asset.exists"),
            ("light.preview", ["light": "Room", "view": "neural"], "usage.needsBake"),
            ("light.bake", ["light": "Room", "degrees": 30], "usage.notUsed"),
            ("light.bake", ["light": "Room", "what": "door", "cpuReference": true], "usage.notUsed"),
            ("light.bake", ["light": "Room", "what": "states"], "light.noStates"),
            ("light.export", ["bake": "Room"], "usage.wrongKind"),
        ]
        for (name, input, code) in cases {
            let answer = await b.run(name, input)
            #expect(answer.error?.code == code, "\(name) \(input): \(answer.error as Any)")
        }
        #expect(await b.jobs.asked.isEmpty)
        await b.project.close()
    }

    @Test func previewShowsTheScene() async throws {
        let b = try await Bench()
        try await b.small()
        let made = try await b.ok("light.preview", ["light": "Room", "maxPixel": 128])
        let output = try #require(made.outputs.first)
        #expect(try colors(b.file(output.path), side: 128) > 5)
        try keep(b.file(output.path), "scene")
        await b.project.close()
    }

    // MARK: Baking, a second or two each

    @Test func bakeWaitsAndMatchesTheToolsOwnFiles() async throws {
        let b = try await Bench()
        var project = try await b.small()
        _ = try await b.ok("light.set", ["light": "Room", "setting": "lamp0.name", "value": "Window"])
        project = try LightFile(b.file("Assets/Room.nlightproject")).project
        let asked = try await b.ok("light.bake", ["light": "Room", "cpuReference": true])
        #expect(asked.job == 1 && asked.warnings.contains { $0.contains("approval") })
        #expect(await b.project.assets().count == 1, "nothing is baked before a person agrees")
        #expect(await b.jobs.asked[0].lane == .gpu)

        let seen = Reports()
        let (asset, url) = try await b.bake(["light": "Room", "name": "Room bake", "cpuReference": true], seen: seen)
        #expect(seen.losses.count == 2 && seen.progress == seen.progress.sorted() && seen.progress.last == 1)
        #expect(asset.kind == "lightbake")

        // The tool's own command line, on the same file.
        let own = b.folder.appending(path: "own"), source = b.file("Assets/Room.nlightproject").path
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        _ = try Engine.run(["train", source, "--out", own.appending(path: "Room.nlight").path])
        _ = try Engine.run(["compare", source, "--out", own.appending(path: "Comparison").path])
        _ = try await b.ok("light.export", ["bake": "Room bake", "name": "Room.nlight"])
        _ = try await b.ok("light.export", ["bake": "Room bake", "format": "folder", "name": "Comparison"])
        for file in ["Room.nlight", "Room.nlightnames"] {
            #expect(try Data(contentsOf: b.file("Exports/light/\(file)")) == Data(contentsOf: own.appending(path: file)), "\(file)")
        }
        let ours = b.file("Exports/light/Comparison"), theirs = own.appending(path: "Comparison")
        #expect(try tree(ours) == tree(theirs))
        for file in try tree(theirs) where !file.hasSuffix(".json") && file != "Quality.md" {
            #expect(try Data(contentsOf: ours.appending(path: file)) == Data(contentsOf: theirs.appending(path: file)), "\(file)")
        }
        // The reports differ only in measured times.
        func table(_ folder: URL) throws -> [[String]] {
            try String(contentsOf: folder.appending(path: "Quality.md"), encoding: .utf8).components(separatedBy: "\n").map {
                var cells = $0.components(separatedBy: " | ")
                if cells.count == 7 { cells.remove(at: 4) }
                return cells
            }
        }
        #expect(try table(ours) == table(theirs))
        for file in try tree(theirs) where file.hasSuffix(".json") {
            #expect(try untimed(ours.appending(path: file)) == untimed(theirs.appending(path: file)), "\(file)")
        }
        let again = await b.run("light.export", ["bake": "Room bake", "name": "Room"])
        #expect(again.error?.code == "export.exists")

        // Mixing without the engine gives the engine's numbers and colors, also with other gains.
        let field = try BakedField(LightBake(url))
        project["exposure"] = 0.75; project["lamp0"] = 2.2; project["lamp1"] = 0.1
        for cpu in [false, true] {
            let mix = try field.mix(project, cpuReference: cpu, mark: true)
            let tool = try Engine.comparison(project, retrain: false, mark: true, cpuReference: cpu) { _, _ in Issue.record("it trained again") }
            #expect(mix.surfaces.count == 6 && mix.samples == tool.count && mix.heldOut == tool.heldOutCount && mix.sceneTriangles == tool.sceneTriangles)
            #expect(mix.boundary == tool.boundaryCount && mix.walls.map(\.index) == tool.wallSamples.map(\.index) && mix.extent == tool.extent)
            for (a, t) in zip(mix.results, tool.results) {
                #expect(a.id == t.id && a.bytes == t.bytes && close(a.heldOut, t.heldOut) && close(a.boundary, t.boundary) && close(a.leakSet, t.leakSet)
                        && close(a.meanExcessLuminance, t.meanExcessLuminance), "\(a) \(t)")
            }
            for (a, t) in zip(mix.surfaces, tool.surfaces) {
                #expect(a.vertices.count == t.vertices.count)
                let worst = zip(a.vertices, t.vertices).reduce(Float(0)) { max($0, ($1.0.position - $1.1.position).max(), ($1.0.color - $1.1.color).max()) }
                #expect(worst < 1e-4, "\(worst)")
            }
        }
        #expect(try LightBake(url).fits(project))
        project["rays"] = 9
        #expect(try !LightBake(url).fits(project))

        for view in ["neural", "error"] {
            let made = try await b.ok("light.preview", ["light": "Room bake", "view": .string(view), "maxPixel": 128])
            #expect(try colors(b.file(#require(made.outputs.first).path), side: 128) > 20)
            try keep(b.file(made.outputs[0].path), view)
        }
        let facts = try await b.ok("light.inspect", ["light": "Room bake"]).result["facts"]
        #expect(facts?["what"] == "field" && facts?["heldOut"]?.intValue ?? 0 > 0)

        // project.export, with a profile that names this module's formats.
        try FileManager.default.createDirectory(at: b.file("Profiles"), withIntermediateDirectories: true)
        let profile: JSONValue = ["name": "all", "upAxis": "y", "units": "m", "normalY": "+y", "layout": "{name}",
                                  "formats": ["light": ["source"], "lightbake": ["nlight", "folder"]]]
        try profile.data().write(to: b.file("Profiles/all.json"))
        _ = try await b.ok("project.export", ["profile": "all"])
        #expect(try Data(contentsOf: b.file("Exports/all/Export/Room bake/Room bake.nlight")) == Data(contentsOf: own.appending(path: "Room.nlight")))
        // The profile that ships takes the bake, and not the project, which no game loads. Blender opens neither.
        let shipped = try await b.ok("project.export", ["profile": "generic"])
        #expect(shipped.warnings.contains { $0.contains("Room (light)") })
        #expect(try Data(contentsOf: b.file("Exports/generic/Export/lightbake/Room bake/Room bake.nlight")) == Data(contentsOf: own.appending(path: "Room.nlight")))
        #expect(FileManager.default.fileExists(atPath: b.file("Exports/generic/Export/lightbake/Room bake/Room bake.nlightnames").path))
        #expect(await b.run("project.export", ["profile": "blender"]).error?.code == "export.nothing")
        // Other axes are not supported, so it says so.
        let turned: JSONValue = ["name": "turned", "upAxis": "z", "units": "cm", "normalY": "+y", "layout": "{name}", "formats": ["lightbake": ["nlight"]]]
        try turned.data().write(to: b.file("Profiles/turned.json"))
        #expect(try await b.ok("project.export", ["profile": "turned"]).warnings.contains { $0.contains("asks for units cm, upAxis z") })
        let note = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: b.file("Exports/turned/Export/Room bake/origin.json")))
        #expect(note["data"] == ["nlight": ["upAxis": "y", "units": "m"]])
        await b.project.close()
    }

    @Test func movingPartsAndDoorMatch() async throws {
        let b = try await Bench()
        let project = try await b.small("Shutters", from: "Shutters.nlightproject")
        let (_, states) = try await b.bake(["light": "Shutters", "name": "States", "what": "states"])
        let own = b.folder.appending(path: "own")
        try GeometryBake(project).export(to: own)
        #expect(try tree(states.appending(path: "States")) == tree(own))
        for file in try tree(own) where !file.hasSuffix(".json") {
            #expect(try Data(contentsOf: states.appending(path: "States/\(file)")) == Data(contentsOf: own.appending(path: file)), "\(file)")
        }
        _ = try await b.ok("light.export", ["bake": "States"])
        #expect(FileManager.default.fileExists(atPath: b.file("Exports/light/States.nlight").path))

        let room = try await b.small()
        let (_, door) = try await b.bake(["light": "Room", "name": "Door", "what": "door", "degrees": 45])
        let ownDoor = b.folder.appending(path: "door")
        try DoorBake(room, openDegrees: 45).export(to: ownDoor)
        #expect(try tree(door.appending(path: "Door")) == tree(ownDoor))
        for file in try tree(ownDoor) where !file.hasSuffix(".json") {
            #expect(try Data(contentsOf: door.appending(path: "Door/\(file)")) == Data(contentsOf: ownDoor.appending(path: file)), "\(file)")
        }
        #expect(await b.run("light.export", ["bake": "Door"]).error?.code == "light.noField")
        #expect(await b.run("light.export", ["bake": "Door", "format": "folder"]).ok)
        let both = try await b.ok("project.export", ["profile": "generic"])
        #expect(both.warnings.contains { $0.contains("door study") })
        #expect(FileManager.default.fileExists(atPath: b.file("Exports/generic/Export/lightbake/States/States.nlight").path))
        await b.project.close()
    }

    /// A name only has to be unique within one kind, so a bake is called like its project.
    @Test func aBakeMayHaveTheNameOfItsProject() async throws {
        let b = try await Bench()
        _ = try await b.small()
        let (bake, _) = try await b.bake(["light": "Room"])
        #expect(bake.name == "Room")
        let project = try #require(await b.project.assets().first { $0.kind == LightModule.kindID })
        #expect(try await b.ok("light.inspect", ["light": "Room"]).result["asset"]?.stringValue == project.id)
        #expect(try await b.ok("light.export", ["bake": "Room"]).outputs.contains { $0.path.hasSuffix("Room.nlight") })
        // Only a bake has the other views.
        _ = try await b.ok("light.preview", ["light": "Room", "maxPixel": 64])
        _ = try await b.ok("light.preview", ["light": "Room", "view": "sh2", "maxPixel": 64])
        #expect(await b.run("light.bake", ["light": "Room"]).error?.code == "asset.exists")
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
            let made = await b.run("light.create", ["name": "Copy", "from": .string(file.path)], dry: dry)
            #expect(made.ok && made.warnings.filter { $0.contains("not copied: notes.txt") }.count == 1, "\(made)")
        }
        #expect(await b.run("light.create", ["name": "New"]).warnings.allSatisfy { !$0.contains("not copied") })
        await b.project.close()
    }

    /// What a person says about their file when they make the asset stays with it through changes, bakes and exports.
    @Test func theOriginKeepsWhoseContentItIs() async throws {
        let b = try await Bench()
        _ = try await b.ok("light.create", ["name": "Room", "license": "CC-BY-4.0", "commercialUse": "yes"])
        for (setting, value) in [("rays", "8"), ("level", "2"), ("epochs", "2")] { _ = try await b.ok("light.set", ["light": "Room", "setting": .string(setting), "value": .string(value)]) }
        _ = try await b.bake(["light": "Room", "name": "Baked"])
        for format in ["nlight", "folder"] { _ = try await b.ok("light.export", ["bake": "Baked", "format": .string(format)]) }
        func note(_ path: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: b.file("Exports/\(path)"))) }
        let game = try note("light/Baked.nlight.origin.json"), folder = try note("light/Baked.origin.json")
        #expect(game["commercialUse"] == "yes" && game["licenses"] == [["part": "scene", "license": "CC-BY-4.0"]], "\(game)")
        #expect(game["sources"]?.arrayValue?.map { $0["name"] ?? .null } == ["Baked", "Room"] && game["state"] == "current" && game["madeBy"]?["command"] == "light.bake")
        // The folder also holds the tool's own decoders.
        #expect(folder["licenses"]?.arrayValue?.last == ["part": .string("\(LightModule.descriptor.name) decoders"), "license": "Apache-2.0"], "\(folder)")
        #expect(try tree(b.file("Exports/light/Baked")).contains { $0.hasSuffix(".h") || $0.hasSuffix(".metal") })
        await b.project.close()
    }

    /// The tool adds optional fields without a new version number, so a file of a newer version opens here. Saving it must not drop them.
    @Test func fieldsOfANewerVersionAreNotDropped() async throws {
        let files = samples(in: examples, Studio.projectExtension)
        var levels = Set<String>()
        for file in files {
            levels.formUnion(try checkUnknownFields(in: LightFile(file).history.current, file.lastPathComponent) { try Project.read($0).encoded() })
        }
        #expect(files.count >= 4 && levels.contains("") && levels.count >= 2, "\(files.count) files, \(levels.sorted())")

        let b = try await Bench()
        let newer = b.folder.appending(path: "Newer.\(Studio.projectExtension)")
        try JSONDecoder().decode(JSONValue.self, from: Project().encoded()).adding("addedLater", ["amount": 0.5]).data().write(to: newer)
        _ = try await b.ok("light.create", ["name": "Newer", "from": .string(newer.path)])
        let stored = b.file("Assets/Newer.\(Studio.projectExtension)")
        #expect(try Data(contentsOf: stored) == Data(contentsOf: newer))
        for dry in [true, false] {
            let error = await b.run("light.set", ["light": "Newer", "setting": "rays", "value": "9"], dry: dry).error
            #expect(error?.code == "asset.newerVersion" && error?.message.contains("addedLater") == true, "\(error as Any)")
        }
        #expect(try Data(contentsOf: stored) == Data(contentsOf: newer))
        await b.project.close()
    }

    /// A long bake must not be lost because of a file that the result can do without.
    @Test func whatIsBakedStays() async throws {
        let b = try await Bench()
        try await b.small()
        _ = try await b.ok("light.bake", ["light": "Room", "name": "Late", "cpuReference": true])
        let request = await b.jobs.asked[0], folder = "Late.nlightbake/"
        let blocked = try await b.work(request, once: folder + LightBake.fieldName, blocked: [folder + LightBake.cpuRowsName])
        let missing = blocked.result["warnings"]?.arrayValue?.compactMap(\.stringValue) ?? []
        #expect(missing.count == 1 && missing[0].contains("CPU"), "\(missing)")
        // It says itself that it has no CPU reference, so nothing asks it for one.
        #expect(try !LightBake(blocked.file).manifest.cpuReference && !tree(blocked.file).contains(LightBake.cpuRowsName))
        #expect(try LightBake(blocked.file).fits(LightBake(blocked.file).project))
        #expect(try !BakedField(LightBake(blocked.file)).hasCPUReference)

        let late = try await b.work(request, once: folder + LightBake.fieldName, stop: true)
        #expect(try tree(late.file).allSatisfy { [LightBake.manifestName, LightBake.projectName, "Field.nlight", "Field.nlightnames"].contains($0) })
        #expect(late.result["warnings"]?.arrayValue?.count == 3, "\(late.result["warnings"] as Any)")
        #expect(try Data(contentsOf: late.file.appending(path: LightBake.fieldName)) == Data(contentsOf: blocked.file.appending(path: LightBake.fieldName)))
        // The field goes into a game. The editor doesn't show a bake that it can't draw.
        #expect(try !LightBake(late.file).fits(LightBake(late.file).project))
        let asset = try await b.project.add(staged: late.file, name: "Late", kind: request.resultKind, tool: request.tool,
                                            origin: Origin(command: request.command, settings: request.input, sources: request.sources), caller: .cli)
        _ = try await b.ok("light.export", ["bake": .string(asset.id)])
        #expect(try await b.ok("light.inspect", ["light": .string(asset.id)]).result["facts"]?["what"] == "field")
        #expect(await b.run("light.export", ["bake": .string(asset.id), "format": "folder"]).error?.code == "light.unreadableBake")
        await b.project.close()
    }

    @Test func stoppingLeavesNoBake() async throws {
        let b = try await Bench()
        try await b.small()
        _ = try await b.ok("light.bake", ["light": "Room"])
        let request = await b.jobs.asked[0]
        await #expect(throws: CancellationError.self) { _ = try await b.work(request, stopAfter: 0) }
        #expect(await b.project.assets().count == 1)
        await b.project.close()
    }

    /// The whole way: ask, wait, approve, a process of its own, and the result in the project.
    @Test func worksInAWorkerProcess() async throws {
        let b = try await Bench()
        try await b.small()
        let worker = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appending(path: "LightTestWorker")
        let center = JobCenter(projectRoot: b.project.root, workerExecutable: worker)
        let asked = await b.run("light.bake", ["light": "Room", "name": "Baked"], jobs: center)
        let id = try #require(asked.job, "\(asked.error as Any)")
        try await Task.sleep(for: .seconds(1))
        #expect(try await center.job(id).state == .waitingForApproval)
        _ = try await center.approve(id)
        var status = try await center.job(id)
        for _ in 0..<300 where !status.state.isFinished {
            try await Task.sleep(for: .milliseconds(200))
            status = try await center.job(id)
        }
        #expect(status.state == .done, "\(status.log)")
        // The time limit only catches a run that hangs, so a normal one must stay far below it.
        let log = try String(contentsOf: b.file(status.log), encoding: .utf8)
        let seconds = try #require(log.firstMatch(of: /Done in ([0-9.]+) s/).flatMap { Double($0.1) }, "\(log)")
        #expect(seconds < status.request.timeLimit / 10, "\(seconds) s of \(status.request.timeLimit)")
        let added = try await center.settle(into: b.project)
        #expect(added.map(\.name) == ["Baked"])
        let bake = try LightBake(b.project.url(of: #require(added.first)))
        #expect(try bake.report().methods.count == 4)
        await b.project.close()
    }
}

private final class Marker {}

private func close(_ a: Double?, _ b: Double?) -> Bool {
    guard let a, let b else { return a == nil && b == nil }
    return abs(a - b) <= 1e-5 * max(1, abs(b))
}

/// How many different colors a square PNG has.
private func colors(_ url: URL, side: Int) throws -> Int {
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(image.width == side && image.height == side)
    let data = try #require(image.dataProvider?.data as Data?), step = image.bitsPerPixel / 8
    var seen = Set<Data>()
    for y in 0..<side { for x in 0..<side { let at = y * image.bytesPerRow + x * step; seen.insert(data[at..<at + 3]) } }
    return seen.count
}

/// A report without its measured times.
private func untimed(_ url: URL) throws -> JSONValue {
    func strip(_ v: JSONValue) -> JSONValue {
        switch v {
        case .object(let o): .object(o.filter { !["microseconds", "gpu"].contains($0.key) }.mapValues(strip))
        case .array(let a): .array(a.map(strip))
        default: v
        }
    }
    return strip(try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url)))
}

/// Set GT_PICTURE_DIR to look at the pictures.
private func keep(_ url: URL, _ name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["GT_PICTURE_DIR"] else { return }
    try Data(contentsOf: url).write(to: URL(fileURLWithPath: folder).appending(path: "light-\(name).png"))
}

/// The tool's gallery scene with the lights of its light example.
private func litGallery(in folder: URL) throws -> URL {
    func json(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: examples.appending(path: name))) as? [String: Any])
    }
    var scene = try json("Gallery.gltf")
    let lights = try json("Lights.gltf")
    var nodes = scene["nodes"] as? [[String: Any]] ?? [], scenes = scene["scenes"] as? [[String: Any]] ?? []
    var roots = scenes[0]["nodes"] as? [Int] ?? []
    for var node in lights["nodes"] as? [[String: Any]] ?? [] where node["extensions"] != nil {
        node["children"] = nil
        roots.append(nodes.count)
        nodes.append(node)
    }
    scenes[0]["nodes"] = roots
    scene["nodes"] = nodes; scene["scenes"] = scenes; scene["extensions"] = lights["extensions"]
    let url = folder.appending(path: "Lit.gltf")
    try JSONSerialization.data(withJSONObject: scene).write(to: url)
    return url
}
