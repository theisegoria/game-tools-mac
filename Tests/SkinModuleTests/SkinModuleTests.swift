import Foundation
import GTCore
import ImageIO
import NeuralSkinStudioKit
import Testing
@testable import SkinModule

@Suite(.serialized) struct SkinModuleTests {
    @Test func commandListIsSound() {
        let registry = CommandRegistry(modules: [SkinModule.self])
        #expect(registry.problems(plainText: ["skin.export.profile", "skin.export.name"]) == [])
        #expect(registry.commands.map(\.name) == ["skin.check", "skin.create", "skin.export", "skin.inspect", "skin.preview", "skin.set", "skin.train"])
        #expect(SkinModule.descriptor.toolVersion == Studio.version)
        for name in ["skin.create", "skin.train"] {
            let summary = registry.commands.first { $0.name == name }?.summary ?? ""
            #expect(summary.contains("one joint") && summary.contains("one axis"))
        }
    }

    @Test func createSetUndo() async throws {
        let b = try await Bench()
        let made = try await b.ok("skin.create", ["name": "Arm"])
        let path = b.file("Assets/Arm.nskinproject"), original = try Data(contentsOf: path)
        #expect(try made.outputs == [OutputFile(path: "Assets/Arm.nskinproject", size: original.count, sha256: FileHash.sha256(of: path))])
        #expect(try await b.ok("skin.set", ["skin": "Arm", "setting": "bend", "value": "90"]).result["changed"] == true)
        #expect(try Project.read(Data(contentsOf: path))["bend"] == 90)
        #expect(try await b.project.undo() != nil)
        #expect(try Data(contentsOf: path) == original)
        #expect(try await b.project.redo() != nil)

        for (setting, value) in [("guardedTraining", "true"), ("posedDents", "true"), ("guardFolds", "true"), ("gradient", "1.5"), ("dentRegion", "moving"), ("maxAngle", "120")] {
            #expect(try await b.ok("skin.set", ["skin": "Arm", "setting": .string(setting), "value": .string(value)]).result["changed"] == true, "\(setting)")
        }
        let same = try await b.ok("skin.set", ["skin": "Arm", "setting": "bend", "value": "90"])
        #expect(same.result["changed"] == false && same.outputs.isEmpty)
        let controls = try await b.ok("skin.inspect", ["skin": "Arm"]).result["facts"]?["controls"]
        #expect(controls?["bend"]?.doubleValue == 90 && controls?["dentRegion"] == "moving" && controls?["guardedTraining"] == true)
        await b.project.close()
    }

    @Test func filesOpenBothWays() async throws {
        let b = try await Bench()
        let source = examples.appending(path: "History.nskinproject")
        _ = try await b.ok("skin.create", ["name": "Old", "from": .string(source.path)])
        let path = b.file("Assets/Old.nskinproject")
        #expect(try Data(contentsOf: path) == Data(contentsOf: source))
        let before = try HistoryTimeline(data: Data(contentsOf: path), tool: Studio.cli)
        _ = try await b.ok("skin.set", ["skin": "Old", "setting": "bend", "value": "33"])
        var after = try HistoryTimeline(data: Data(contentsOf: path), tool: Studio.cli)
        try after.verify()
        #expect(after.enrolled && after.undoName == "Set bend" && after.cursor == before.cursor + 1)
        #expect(try tool(["inspect", path.path]).contains("33"))
        try after.undo()
        #expect(after.current == before.current)
        for name in ["Sample", "Dents", "Elastic", "History"] {
            _ = try await b.ok("skin.create", ["name": .string(name), "from": .string(examples.appending(path: "\(name).nskinproject").path)])
            #expect(try await b.ok("skin.check", ["skin": .string(name)]).result["triangles"]?.intValue ?? 0 > 0)
        }
        await b.project.close()
    }

    @Test func importMatchesTheToolsOwn() async throws {
        let b = try await Bench(), mesh = try column(in: b.folder), own = b.folder.appending(path: "own.nskinproject")
        _ = try await b.ok("skin.create", ["name": "Column", "mesh": .string(mesh.path)])
        try tool(["import", mesh.path, "--out", own.path])
        let ours = try SkinFile(b.file("Assets/Column.nskinproject")).project, theirs = try SkinFile(own).project
        #expect(ours.input == theirs.input && ours.inputName == theirs.inputName && ours.values == theirs.values, "\(ours.values) \(theirs.values)")

        _ = try await b.ok("skin.create", ["name": "Turned", "mesh": .string(mesh.path), "joint": 1, "axis": "x",
                                          "contacts": .string(examples.appending(path: "Press.json").path)])
        let facts = try await b.ok("skin.inspect", ["skin": "Turned"]).result["facts"]
        #expect(facts?["joint"] == 1 && facts?["axis"] == "X" && facts?["contacts"] == 1)
        #expect(await b.run("skin.set", ["skin": "Turned", "setting": "joint", "value": "9"]).error?.code == "usage.badJoint")
        #expect(await b.run("skin.set", ["skin": "Turned", "setting": "axis", "value": "z"]).ok)
        await b.project.close()
    }

    @Test func dryRunsWriteNothing() async throws {
        let b = try await Bench()
        #expect(await b.run("skin.create", ["name": "Arm"], dry: true).ok)
        #expect(await b.project.assets().isEmpty)
        try await b.small()
        let before = try tree(b.project.root)
        for (name, input) in [("skin.set", ["skin": "Arm", "setting": "bend", "value": "20"]), ("skin.preview", ["skin": "Arm"]),
                              ("skin.export", ["skin": "Arm"]), ("skin.train", ["skin": "Arm"])] as [(String, JSONValue)] {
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
        let bad = b.folder.appending(path: "bad.gltf"), broken = b.folder.appending(path: "bad.nskinproject")
        for url in [bad, broken] { try Data("{}".utf8).write(to: url) }
        let cases: [(String, JSONValue, String)] = [
            ("skin.set", ["skin": "Arm", "setting": "bend", "value": "900"], "usage.outOfRange"),
            ("skin.set", ["skin": "Arm", "setting": "iterations", "value": "1.5"], "usage.wrongType"),
            ("skin.set", ["skin": "Arm", "setting": "bend", "value": "nan"], "usage.wrongType"),
            ("skin.set", ["skin": "Arm", "setting": "energy", "value": "maybe"], "usage.wrongType"),
            ("skin.set", ["skin": "Arm", "setting": "axis", "value": "w"], "usage.badChoice"),
            ("skin.set", ["skin": "Arm", "setting": "colour", "value": "1"], "usage.unknownSetting"),
            ("skin.set", ["skin": "Arm", "setting": "joint", "value": "2"], "usage.notUsed"),
            ("skin.set", ["skin": "Arm", "setting": "posedDents", "value": "true"], "usage.notUsed"),
            ("skin.create", ["name": "a/b"], "usage.badName"),
            ("skin.create", ["name": "New", "mesh": .string(bad.path)], "usage.badMesh"),
            ("skin.create", ["name": "New", "contacts": .string(bad.path)], "usage.badContacts"),
            ("skin.create", ["name": "New", "from": .string(bad.path)], "usage.wrongFile"),
            ("skin.create", ["name": "New", "from": .string(broken.path)], "skin.unreadable"),
            ("skin.create", ["name": "Arm"], "asset.exists"),
            ("skin.export", ["skin": "Arm", "format": "glb"], "usage.needsTraining"),
            ("skin.export", ["skin": "Arm", "name": "../x"], "usage.badName"),
        ]
        for (name, input, code) in cases {
            let answer = await b.run(name, input)
            #expect(answer.error?.code == code, "\(name) \(input): \(answer.error as Any)")
        }
        #expect(await b.project.assets().count == 1)
        // Another program's change is never overwritten or trained.
        let path = b.file("Assets/Arm.nskinproject")
        var other = try SkinFile(path).project
        other["bend"] = 44
        try other.encoded().write(to: path)
        #expect(await b.run("skin.set", ["skin": "Arm", "setting": "bend", "value": "20"]).error?.code == "asset.changedOutside")
        #expect(await b.run("skin.train", ["skin": "Arm"]).error?.code == "asset.changedOutside")
        #expect(try SkinFile(path).project == other)
        #expect(await b.jobs.asked.isEmpty)
        await b.project.close()
    }

    @Test func previewsShowDifferentThings() async throws {
        let b = try await Bench()
        try await b.small()
        _ = try await b.ok("skin.set", ["skin": "Arm", "setting": "cell", "value": "3"])
        var seen = Set<Data>()
        for view in SkinModule.views {
            let made = try await b.ok("skin.preview", ["skin": "Arm", "view": .string(view), "maxPixel": 128])
            let file = b.file(try #require(made.outputs.first).path)
            #expect(try colors(file, side: 128) > 5, "\(view)")
            seen.insert(try Data(contentsOf: file))
            try keep(file, view)
        }
        #expect(seen.count == SkinModule.views.count)
        let bent = try await b.ok("skin.preview", ["skin": "Arm", "bend": 20, "maxPixel": 128])
        #expect(try !seen.contains(Data(contentsOf: b.file(bent.outputs[0].path))))
        await b.project.close()
    }

    @Test func poseMatchesTheToolsOwn() async throws {
        let b = try await Bench()
        _ = try await b.ok("skin.create", ["name": "Arm", "contacts": .string(examples.appending(path: "Press.json").path)])
        for (setting, value) in [("cell", "4"), ("iterations", "3")] {
            _ = try await b.ok("skin.set", ["skin": "Arm", "setting": .string(setting), "value": .string(value)])
        }
        let own = b.folder.appending(path: "own.obj")
        try tool(["solve", b.file("Assets/Arm.nskinproject").path, "--out", own.path])
        let sent = try await b.ok("skin.export", ["skin": "Arm"])
        #expect(sent.outputs.map(\.path).sorted() == ["Exports/skin/Arm.obj", "Exports/skin/Arm.obj.origin.json"])
        #expect(try Data(contentsOf: b.file("Exports/skin/Arm.obj")) == Data(contentsOf: own))
        #expect(await b.run("skin.export", ["skin": "Arm"]).error?.code == "export.exists")
        let blender = try await b.ok("project.export", ["profile": "blender"])
        #expect(blender.warnings.contains { $0.contains("the obj export has upAxis y") })
        #expect(sent.result["origin"]?["data"] == ["obj": ["upAxis": "y", "units": "m"]])
        #expect(try Data(contentsOf: b.file("Exports/blender/Export/skin/Arm/Arm.obj")) == Data(contentsOf: own))
        await b.project.close()
    }

    // MARK: Training, a second or two each

    @Test func trainingWaitsAndMatchesTheToolsOwnFiles() async throws {
        let b = try await Bench()
        let project = try await b.small()
        let asked = try await b.ok("skin.train", ["skin": "Arm"])
        #expect(asked.job == 1 && asked.warnings.contains { $0.contains("approval") })
        #expect(await b.project.assets().count == 1, "nothing is trained before a person agrees")
        #expect(await b.jobs.asked[0].lane == .gpu)

        let seen = Reports()
        let (asset, url) = try await b.train(["skin": "Arm", "name": "Arm trained", "elastic": true, "cloth": true], seen: seen)
        #expect(seen.samples > 0 && seen.progress == seen.progress.sorted() && seen.progress.last == 1)
        #expect(asset.kind == "skintraining")

        // The tool's own command line, in a process of its own, on the same file.
        let source = b.file("Assets/Arm.nskinproject").path, own = b.folder.appending(path: "own")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        for (command, format, name) in [("train", "nskinmodel", "Arm.nskinmodel"), ("morph", "gltf", "Arm.gltf"), ("morph", "glb", "Arm.glb"),
                                        ("export-elastic", "elastic", "Arm Elastic Skin"), ("cloth", "cloth", "Arm Surface cache")] {
            let theirs = own.appending(path: name)
            try tool([command, source, "--out", theirs.path])
            _ = try await b.ok("skin.export", ["skin": "Arm trained", "format": .string(format), "name": "Arm"])
            let ours = b.file("Exports/skin/\(name)")
            #expect(try same(ours, theirs) == [], "\(format)")
        }

        // The project inside opens in the tool, with the finished run in its list.
        let training = try SkinTraining(url)
        #expect(training.record.state == .completed && !training.record.samples.isEmpty && training.record.valid)
        #expect(training.project.withoutHistory == project && training.fits(project))
        try tool(["inspect", url.appending(path: SkinTraining.projectName).path])
        var other = project
        other["brushSize"] = 9; other.name = "Else"; other["probe"] = 1
        #expect(training.fits(other), "these do not change the training")
        other["stiffness"] = 31
        #expect(!training.fits(other))

        let facts = try await b.ok("skin.inspect", ["skin": "Arm trained"]).result["facts"]
        #expect(facts?["formats"] == ["cloth", "elastic", "glb", "gltf", "nskinmodel"] && facts?["modelBytes"]?.intValue ?? 0 > 0)
        let made = try await b.ok("skin.preview", ["skin": "Arm trained", "maxPixel": 128])
        #expect(try colors(b.file(#require(made.outputs.first).path), side: 128) > 20)
        try keep(b.file(made.outputs[0].path), "learned")

        // The profiles that ship.
        _ = try await b.ok("project.export", ["profile": "generic"])
        let folder = "Exports/generic/Export/skintraining/Arm trained/Arm trained"
        #expect(try same(b.file(folder + ".nskinmodel"), own.appending(path: "Arm.nskinmodel")) == [])
        #expect(try same(b.file(folder + ".glb"), own.appending(path: "Arm.glb")) == [])
        await b.project.close()
    }

    /// A name only has to be unique within one kind, so a training is called like its project.
    @Test func aTrainingMayHaveTheNameOfItsProject() async throws {
        let b = try await Bench()
        _ = try await b.small()
        let (training, _) = try await b.train(["skin": "Arm"])
        #expect(training.name == "Arm")
        let project = try #require(await b.project.assets().first { $0.kind == SkinModule.kindID })
        #expect(try await b.ok("skin.inspect", ["skin": "Arm"]).result["asset"]?.stringValue == project.id)
        // The format says which one an export means.
        #expect(try await b.ok("skin.export", ["skin": "Arm", "format": "obj"]).outputs.contains { $0.path.hasSuffix("Arm.obj") })
        #expect(try await b.ok("skin.export", ["skin": "Arm", "format": "nskinmodel"]).outputs.contains { $0.path.hasSuffix("Arm.nskinmodel") })
        #expect(await b.run("skin.train", ["skin": "Arm"]).error?.code == "asset.exists")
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
            let made = await b.run("skin.create", ["name": "Copy", "from": .string(file.path)], dry: dry)
            #expect(made.ok && made.warnings.filter { $0.contains("not copied: notes.txt") }.count == 1, "\(made)")
        }
        #expect(await b.run("skin.create", ["name": "New"]).warnings.allSatisfy { !$0.contains("not copied") })
        await b.project.close()
    }

    /// What a person says about their file when they make the asset stays with it through changes, training and exports.
    @Test func theOriginKeepsWhoseContentItIs() async throws {
        let b = try await Bench()
        _ = try await b.ok("skin.create", ["name": "Arm", "license": "Shop terms", "commercialUse": "no"])
        for (setting, value) in [("cell", "15"), ("iterations", "1")] { _ = try await b.ok("skin.set", ["skin": "Arm", "setting": .string(setting), "value": .string(value)]) }
        _ = try await b.train(["skin": "Arm", "name": "Trained"])
        _ = try await b.ok("skin.export", ["skin": "Trained", "format": "glb"])
        func note(_ path: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: b.file("Exports/\(path)"))) }
        let single = try note("skin/Trained.glb.origin.json")
        #expect(single["commercialUse"] == "no" && single["licenses"] == [["part": "character", "license": "Shop terms"]], "\(single)")
        #expect(single["sources"]?.arrayValue?.map { $0["name"] ?? .null } == ["Trained", "Arm"] && single["state"] == "current" && single["madeBy"]?["command"] == "skin.train")
        _ = try await b.ok("project.export", ["profile": "generic"])
        #expect(try note("generic/Export/skintraining/Trained/origin.json")["commercialUse"] == "no")
        await b.project.close()
    }

    /// The tool adds optional fields without a new version number, so a file of a newer version opens here. Saving it must not drop them.
    @Test func fieldsOfANewerVersionAreNotDropped() async throws {
        let files = samples(in: examples, Studio.projectExtension)
        var levels = Set<String>()
        for file in files {
            levels.formUnion(try checkUnknownFields(in: SkinFile(file).history.current, file.lastPathComponent) { try Project.read($0).encoded() })
        }
        #expect(files.count >= 4 && levels.contains("") && levels.count >= 2, "\(files.count) files, \(levels.sorted())")

        let b = try await Bench()
        let newer = b.folder.appending(path: "Newer.\(Studio.projectExtension)")
        try JSONDecoder().decode(JSONValue.self, from: Project().encoded()).adding("addedLater", ["amount": 0.5]).data().write(to: newer)
        _ = try await b.ok("skin.create", ["name": "Newer", "from": .string(newer.path)])
        let stored = b.file("Assets/Newer.\(Studio.projectExtension)")
        #expect(try Data(contentsOf: stored) == Data(contentsOf: newer))
        for dry in [true, false] {
            let error = await b.run("skin.set", ["skin": "Newer", "setting": "stiffness", "value": "31"], dry: dry).error
            #expect(error?.code == "asset.newerVersion" && error?.message.contains("addedLater") == true, "\(error as Any)")
        }
        #expect(try Data(contentsOf: stored) == Data(contentsOf: newer))
        await b.project.close()
    }

    @Test func aCharacterTrainsWithoutExtras() async throws {
        let b = try await Bench(), mesh = try column(in: b.folder)
        _ = try await b.ok("skin.create", ["name": "Column", "mesh": .string(mesh.path), "joint": 1, "axis": "x"])
        for (setting, value) in [("cell", "4"), ("iterations", "1")] {
            _ = try await b.ok("skin.set", ["skin": "Column", "setting": .string(setting), "value": .string(value)])
        }
        _ = try await b.train(["skin": "Column"])
        #expect(await b.run("skin.export", ["skin": "Column", "format": "cloth"]).error != nil)
        let own = b.folder.appending(path: "own.nskinmodel")
        try tool(["train", b.file("Assets/Column.nskinproject").path, "--out", own.path])
        let training = try #require(await b.project.assets().first { $0.kind == "skintraining" })
        let project = try #require(await b.project.assets().first { $0.kind == "skin" }).id
        #expect(try same(b.project.url(of: training).appending(path: "Skin.nskinmodel"), own) == [])
        #expect(await b.run("skin.export", ["skin": .string(training.id), "format": "elastic"]).error?.code == "skin.notTrained")
        #expect(await b.run("skin.train", ["skin": .string(project)]).error?.code == "asset.exists")
        await b.project.close()
    }

    /// Hours of training must not be lost because of a file that the result can do without.
    @Test func whatIsTrainedStays() async throws {
        let b = try await Bench()
        try await b.small()
        _ = try await b.ok("skin.train", ["skin": "Arm", "name": "Late", "elastic": true, "cloth": true])
        let request = try #require(await b.jobs.asked.last), folder = "Late.nskintraining/"

        // Something stands where two of the files should go.
        let blocked = try await b.work(request, once: folder + "Skin.nskinmodel", blocked: ["Morph.glb", "Elastic"].map { folder + $0 })
        #expect(try tree(blocked.file).filter { !$0.contains("/") } == ["Cloth", "Morph.gltf", "Project.nskinproject", "Skin.nskinmodel", "Training.json"])
        let missing = blocked.result["warnings"]?.arrayValue?.compactMap(\.stringValue) ?? []
        #expect(missing.count == 2 && missing[0].contains("GLB") && missing[1].contains("elastic contacts"), "\(missing)")

        // A stop that comes when the model is there.
        let late = try await b.work(request, once: folder + "Skin.nskinmodel", stop: true)
        #expect(try tree(late.file) == ["Project.nskinproject", "Skin.nskinmodel", "Training.json"])
        #expect(late.result["warnings"]?.arrayValue?.count == 4)
        #expect(try Data(contentsOf: late.file.appending(path: "Skin.nskinmodel")) == Data(contentsOf: blocked.file.appending(path: "Skin.nskinmodel")))

        // It is a whole result without them: it opens, says what it has, and one missing file does not stop an export of everything.
        let asset = try await b.project.add(staged: late.file, name: "Late", kind: request.resultKind, tool: request.tool,
                                            origin: Origin(command: request.command, settings: request.input, sources: request.sources), caller: .cli)
        #expect(try await b.ok("skin.inspect", ["skin": .string(asset.id)]).result["facts"]?["formats"] == ["nskinmodel"])
        let exported = try await b.ok("project.export", ["profile": "generic"])
        #expect(exported.warnings.contains { $0.contains("without glb") }, "\(exported.warnings)")
        #expect(FileManager.default.fileExists(atPath: b.file("Exports/generic/Export/skintraining/Late/Late.nskinmodel").path))
        await b.project.close()
    }

    @Test func stoppingLeavesNothing() async throws {
        let b = try await Bench()
        try await b.small()
        _ = try await b.ok("skin.train", ["skin": "Arm"])
        let request = await b.jobs.asked[0]
        await #expect(throws: CancellationError.self) { _ = try await b.work(request, stopAfter: 0) }
        #expect(await b.project.assets().count == 1)
        #expect(try !tree(b.project.root).contains { $0.contains("nskintraining") })
        await b.project.close()
    }

    /// The whole way: ask, wait, approve, a process of its own, and the result in the project.
    @Test func worksInAWorkerProcess() async throws {
        let b = try await Bench()
        try await b.small()
        let worker = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appending(path: "SkinTestWorker")
        let center = JobCenter(projectRoot: b.project.root, workerExecutable: worker)
        let asked = await b.run("skin.train", ["skin": "Arm", "name": "Trained"], jobs: center)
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
        let added = try await center.settle(into: b.project)
        #expect(added.map(\.name) == ["Trained"])
        let training = try SkinTraining(b.project.url(of: #require(added.first)))
        #expect(training.file("glb") != nil && training.file("cloth") == nil)
        await b.project.close()
    }
}

/// The files that differ between two files or folders.
private func same(_ a: URL, _ b: URL) throws -> [String] {
    var folder: ObjCBool = false
    guard FileManager.default.fileExists(atPath: b.path, isDirectory: &folder), folder.boolValue else {
        return try Data(contentsOf: a) == Data(contentsOf: b) ? [] : [a.lastPathComponent]
    }
    let files = try tree(b)
    guard try tree(a) == files, !files.isEmpty else { return ["\(try tree(a)) \(files)"] }
    return try files.filter { try Data(contentsOf: a.appending(path: $0)) != Data(contentsOf: b.appending(path: $0)) }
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

/// Set GT_PICTURE_DIR to look at the pictures.
private func keep(_ url: URL, _ name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["GT_PICTURE_DIR"] else { return }
    try Data(contentsOf: url).write(to: URL(fileURLWithPath: folder).appending(path: "skin-\(name).png"))
}
