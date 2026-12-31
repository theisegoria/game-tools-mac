import Foundation
import GTCore
import ImageIO
import NeuralMotionStudioKit
import Testing
@testable import MotionModule

private let walk = examples.appending(path: "Blender/Walk.glb")
/// Made by the tool's own code: 120 frames of a made-up walk.
private let capture = examples.deletingLastPathComponent().appending(path: "iOS/Fixtures/walk.motioncapture/take.bvh")

@Suite(.serialized) struct MotionModuleTests {
    @Test func commandListIsSound() {
        let registry = CommandRegistry(modules: [MotionModule.self])
        #expect(registry.problems(plainText: ["motion.export.profile", "motion.export.name"]) == [])
        #expect(registry.commands.map(\.name) == ["motion.check", "motion.create", "motion.export", "motion.inspect", "motion.preview", "motion.set", "motion.train"])
        #expect(MotionModule.jobRunners.map(\.command) == ["motion.train"])
        #expect(MotionModule.descriptor.toolVersion == Studio.version)
    }

    @Test func createSetUndo() async throws {
        let b = try await Bench()
        let made = try await b.ok("motion.create", ["name": "Run"])
        let path = b.file("Assets/Run.nmotionproject"), original = try Data(contentsOf: path)
        #expect(try made.outputs == [OutputFile(path: "Assets/Run.nmotionproject", size: original.count, sha256: FileHash.sha256(of: path))])

        let set = try await b.ok("motion.set", ["motion": "Run", "setting": "speed", "value": "0.8"])
        #expect(set.result["changed"] == true)
        #expect(try Project.read(Data(contentsOf: path))["speed"] == 0.8)
        #expect(try await b.project.undo() != nil)
        #expect(try Data(contentsOf: path) == original)
        #expect(try await b.project.redo() != nil)
        #expect(try Data(contentsOf: path) != original)

        for (setting, value) in [("footPosition", "2"), ("interval", "12"), ("cleanFeet", "true"), ("steadyFeet", "true"), ("guideStance", "true"),
                                 ("lockFeet", "true"), ("conditionedFit", "true"), ("getups", "true"), ("mirror", "true"), ("learned", "1"), ("clip.1.trim", "5-90")] {
            let answer = try await b.ok("motion.set", ["motion": "Run", "setting": .string(setting), "value": .string(value)])
            #expect(answer.result["changed"] == true, "\(setting)")
        }
        let project = try MotionFile(path).project
        #expect(project.cleanFeet && project.steadyFeet && project.guideStance && project.lockControllerFeet && project.conditionedFit && project.demoGetups)
        #expect(project["interval"] == 12 && project["footPosition"] == 2 && project["mirror"] == 1)
        let same = try await b.ok("motion.set", ["motion": "Run", "setting": "interval", "value": "12"])
        #expect(same.result["changed"] == false && same.outputs.isEmpty)
        let trimmed = try await b.ok("motion.set", ["motion": "Run", "setting": "clip.1.trim", "value": "all"])
        #expect(trimmed.result["before"] == "5-90")
        let facts = try await b.ok("motion.inspect", ["motion": "Run"]).result["facts"]
        #expect(facts?["controls"]?["speed"]?.doubleValue == 0.8 && facts?["switches"]?["getups"] == true && facts?["commercialUse"] == "yes")
        await b.project.close()
    }

    @Test func filesOpenBothWays() async throws {
        let b = try await Bench()
        // The tool's file, unchanged, with its history.
        let source = examples.appending(path: "History.nmotionproject")
        _ = try await b.ok("motion.create", ["name": "Old", "from": .string(source.path)])
        let path = b.file("Assets/Old.nmotionproject")
        #expect(try Data(contentsOf: path) == Data(contentsOf: source))
        let before = try HistoryTimeline(data: Data(contentsOf: path), tool: Studio.cli)
        _ = try await b.ok("motion.set", ["motion": "Old", "setting": "speed", "value": "0.7"])
        // Our file, read by the tool's library.
        var after = try HistoryTimeline(data: Data(contentsOf: path), tool: Studio.cli)
        try after.verify()
        #expect(after.enrolled && after.undoName == "Set speed" && after.cursor == before.cursor + 1)
        try after.undo()
        #expect(after.current == before.current)
        _ = try await b.ok("motion.check", ["motion": "Old"])

        // Our file, changed by the tool's own command line, and back.
        let edited = b.folder.appending(path: "Edited.nmotionproject"), plain = b.folder.appending(path: "Plain.nmotionproject")
        _ = try await b.ok("motion.create", ["name": "New", "clips": .string(walk.path)])
        try FileManager.default.copyItem(at: b.file("Assets/New.nmotionproject"), to: plain)
        _ = try Engine.run(["clean", plain.path, "--out", edited.path])
        _ = try await b.ok("motion.create", ["name": "Back", "from": .string(edited.path)])
        #expect(try MotionFile(b.file("Assets/Back.nmotionproject")).project.cleanFeet)

        for name in ["Sample", "Recovery"] {
            _ = try await b.ok("motion.create", ["name": .string(name), "from": .string(examples.appending(path: "\(name).nmotionproject").path)])
            let check = try await b.ok("motion.check", ["motion": .string(name)])
            #expect((check.result["frames"]?.intValue ?? 0) > 0)
        }
        await b.project.close()
    }

    @Test func importMatchesTheToolsOwn() async throws {
        let b = try await Bench()
        let clips = b.folder.appending(path: "clips")
        try FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)
        for name in ["Walk 1.glb", "Walk 2.glb", "Walk 10.glb"] { try FileManager.default.copyItem(at: walk, to: clips.appending(path: name)) }
        try FileManager.default.createSymbolicLink(at: clips.appending(path: "Link.glb"), withDestinationURL: walk)
        try Data("no clip".utf8).write(to: clips.appending(path: "notes.txt"))
        try Data(#"{"motion":"scripted","commercialUse":"no"}"#.utf8).write(to: clips.appending(path: "Walk 2.origin.json"))

        let many = try await b.ok("motion.create", ["name": "Many", "clips": .string(clips.path)])
        #expect(many.result["facts"]?["commercialUse"] == "no", "one clip that may not be sold decides for all")
        guard case .array(let listed)? = many.result["facts"]?["clips"] else { Issue.record("no clips"); return }
        #expect(listed.compactMap { $0["commercialUse"]?.stringValue } == ["unknown", "no", "unknown"])
        _ = try await b.ok("motion.create", ["name": "Capture", "clips": .string(capture.path), "bvhScale": 0.02, "bvhRoot": "add"])

        func same(_ asset: String, _ arguments: [String]) throws {
            let own = b.folder.appending(path: "\(asset).nmotionproject")
            _ = try Engine.run(["import"] + arguments + ["--out", own.path])
            let ours = try unnamed(b.file("Assets/\(asset).nmotionproject")), theirs = try unnamed(own)
            #expect(ours == theirs, "\(asset)")
        }
        try same("Many", ["Walk 1.glb", "Walk 2.glb", "Walk 10.glb"].map { clips.appending(path: $0).path })
        try same("Capture", [capture.path, "--bvh-root", "add", "--bvh-scale", "0.02"])
        let check = try await b.ok("motion.check", ["motion": "Capture", "quality": true])
        #expect((check.result["quality"]?["files"]?.intValue ?? 0) == 1)
        // At the usual scale a foot slides. Scripts must notice, and the report must still say where.
        _ = try await b.ok("motion.create", ["name": "Slide", "clips": .string(capture.path)])
        let slide = await b.run("motion.check", ["motion": "Slide", "quality": true])
        #expect(!slide.ok && slide.exitCode == 1 && slide.error?.code == "motion.findings")
        #expect(slide.result["quality"]?["flagged"]?.intValue == 1 && slide.result["frames"] != nil)
        _ = try await b.ok("motion.check", ["motion": "Slide"])
        _ = try await b.ok("motion.check", ["motion": "Many", "quality": true])
        await b.project.close()
    }

    @Test func dryRunsWriteNothing() async throws {
        let b = try await Bench()
        #expect(await b.run("motion.create", ["name": "Run", "clips": .string(walk.path)], dry: true).ok)
        #expect(await b.project.assets().isEmpty)
        _ = try await b.ok("motion.create", ["name": "Run"])
        let before = try tree(b.project.root)
        for (name, input) in [("motion.set", ["motion": "Run", "setting": "speed", "value": "1"]), ("motion.preview", ["motion": "Run"]),
                              ("motion.export", ["motion": "Run"]), ("motion.train", ["motion": "Run"])] as [(String, JSONValue)] {
            let answer = await b.run(name, input, dry: true)
            #expect(answer.ok && answer.outputs.isEmpty, "\(name): \(answer.error as Any)")
        }
        #expect(try tree(b.project.root) == before)
        #expect(await b.jobs.asked.isEmpty)
        await b.project.close()
    }

    @Test func badInputIsUsage() async throws {
        let b = try await Bench()
        _ = try await b.ok("motion.create", ["name": "Run"])
        let bad = b.folder.appending(path: "bad.glb"), empty = b.folder.appending(path: "empty"), text = b.folder.appending(path: "rig.json")
        try Data("{}".utf8).write(to: bad)
        try Data("{}".utf8).write(to: text)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        func set(_ setting: String, _ value: String) -> JSONValue { ["motion": "Run", "setting": .string(setting), "value": .string(value)] }
        let cases: [(String, JSONValue, String)] = [
            ("motion.set", set("speed", "99"), "usage.outOfRange"),
            ("motion.set", set("speed", "nan"), "usage.wrongType"),
            ("motion.set", set("interval", "10.5"), "usage.wrongType"),
            ("motion.set", set("cleanFeet", "maybe"), "usage.wrongType"),
            ("motion.set", set("colour", "1"), "usage.unknownSetting"),
            ("motion.set", set("up", "x"), "usage.badChoice"),
            ("motion.set", set("tag", "missing"), "usage.badChoice"),
            ("motion.set", set("pinHands", "true"), "usage.notUsed"),
            ("motion.set", set("clip.2.trim", "1-9"), "usage.noSuchClip"),
            ("motion.set", set("clip.1.trim", "9"), "usage.wrongType"),
            ("motion.set", set("clip.1.trim", "9-9"), "usage.outOfRange"),
            ("motion.set", set("clip.1.trim", "0-999999"), "usage.outOfRange"),
            ("motion.create", ["name": "a/b"], "usage.badName"),
            ("motion.create", ["name": "New", "clips": .string(bad.path)], "usage.badClips"),
            ("motion.create", ["name": "New", "clips": .string(empty.path)], "usage.wrongFile"),
            ("motion.create", ["name": "New", "from": .string(bad.path)], "usage.wrongFile"),
            ("motion.create", ["name": "New", "bvhScale": 0.1], "usage.notUsed"),
            ("motion.create", ["name": "New", "clips": .string(walk.path), "bvhRoot": "add"], "usage.notUsed"),
            ("motion.create", ["name": "New", "rig": .string(text.path)], "usage.badRig"),
            ("motion.create", ["name": "Run"], "asset.exists"),
            ("motion.export", ["motion": "Run", "format": "networks"], "usage.notUsed"),
        ]
        for (name, input, code) in cases {
            let answer = await b.run(name, input)
            #expect(answer.error?.code == code, "\(name) \(input): \(answer.error as Any)")
        }
        #expect(await b.project.assets().count == 1)
        await b.project.close()
    }

    @Test func previewShowsTheMotion() async throws {
        let b = try await Bench()
        _ = try await b.ok("motion.create", ["name": "Run", "clips": .string(walk.path)])
        for view in ["clip", "match"] {
            let made = try await b.ok("motion.preview", ["motion": "Run", "view": .string(view), "maxPixel": 256])
            let output = try #require(made.outputs.first)
            #expect(try colors(b.file(output.path), side: 256) > 10)
            if let folder = ProcessInfo.processInfo.environment["GT_PICTURE_DIR"] {
                try Data(contentsOf: b.file(output.path)).write(to: URL(fileURLWithPath: folder).appending(path: "motion-\(view).png"))
            }
        }
        await b.project.close()
    }

    @Test func rigMovesTheMotion() async throws {
        let b = try await Bench()
        _ = try await b.ok("motion.create", ["name": "Long", "rig": .string(examples.appending(path: "LongLegs.json").path)])
        let check = try await b.ok("motion.check", ["motion": "Long"])
        #expect(check.result["retarget"] != nil)
        _ = try await b.ok("motion.set", ["motion": "Long", "setting": "pinHands", "value": "true"])
        let facts = try await b.ok("motion.inspect", ["motion": "Long"]).result["facts"]
        #expect(facts?["rig"]?.stringValue != nil && facts?["commercialUse"] == "unknown", "nothing says who made the rig")

        let own = b.folder.appending(path: "own.nmotionproject")
        try Engine.writeDemo(to: b.folder.appending(path: "demo.nmotionproject"))
        _ = try Engine.run(["retarget", b.folder.appending(path: "demo.nmotionproject").path, examples.appending(path: "LongLegs.json").path, "--out", own.path, "--pin-hands"])
        #expect(try unnamed(b.file("Assets/Long.nmotionproject")) == unnamed(own))
        await b.project.close()
    }

    /// Every format, byte for byte as the tool's command line writes it from the same file.
    @Test func exportsMatchTheToolsOwn() async throws {
        let b = try await Bench()
        _ = try await b.ok("motion.create", ["name": "Run"])
        _ = try await b.ok("motion.set", ["motion": "Run", "setting": "cleanFeet", "value": "true"])
        // The command line refuses a project inside its output's folder, so work on a copy.
        let source = b.folder.appending(path: "Run.nmotionproject"), own = b.folder.appending(path: "own")
        try FileManager.default.copyItem(at: b.file("Assets/Run.nmotionproject"), to: source)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        for (format, command, name) in [("nmotiondb", "features", "Run.nmotiondb"), ("nmguide", "stance-guide", "Run.nmguide"),
                                        ("nmclock", "foot-clock", "Run.nmclock"), ("nbref", "biped", "Run.nbref"), ("cloth", "cloth", "Run Pose arrays")] {
            _ = try Engine.run([command, source.path, "--out", own.appending(path: name).path])
            let made = try await b.ok("motion.export", ["motion": "Run", "format": .string(format)])
            #expect(made.result["file"] == .string("Exports/motion/\(name)"))
            #expect(made.outputs.contains { $0.path == "Exports/motion/\(name).origin.json" } && made.outputs.count > 1, "the file and its origin land together")
            try expectSame(b.file("Exports/motion/\(name)"), own.appending(path: name))
        }
        // The model without learned weights: the editor's own export.
        let project = try MotionFile(source).project
        try Engine.export(project, to: own.appending(path: "Run.nmotion"))
        _ = try await b.ok("motion.export", ["motion": "Run"])
        try expectSame(b.file("Exports/motion/Run.nmotion"), own.appending(path: "Run.nmotion"))
        for (format, kind, name) in [("glb", ClipExport.Format.glb, "Run Animation clips"), ("bvh", .bvh, "Run BVH clips")] {
            try ClipExport.write(project, format: kind, to: own.appending(path: name))
            _ = try await b.ok("motion.export", ["motion": "Run", "format": .string(format)])
            try expectSame(b.file("Exports/motion/\(name)"), own.appending(path: name))
        }
        _ = try await b.ok("motion.export", ["motion": "Run", "format": "runtime"])
        try expectSame(b.file("Exports/motion/Run Runtime"), examples.deletingLastPathComponent().appending(path: "Runtime"))
        #expect(await b.run("motion.export", ["motion": "Run"]).error?.code == "export.exists")

        // BVH has no word for its unit, so the origin file says it.
        #expect(MotionModule.convention("bvh") == DataConvention(upAxis: .y, units: .cm) && MotionModule.convention("glb") == nil)

        // An exported clip comes back in.
        _ = try await b.ok("motion.create", ["name": "Again", "clips": .string(b.file("Exports/motion/Run Animation clips").path)])
        _ = try await b.ok("motion.check", ["motion": "Again"])

        // With learned weights asked for, nothing trains behind the person's back.
        _ = try await b.ok("motion.set", ["motion": "Run", "setting": "learned", "value": "1"])
        #expect(await b.run("motion.export", ["motion": "Run", "name": "Second"]).error?.code == "motion.needsTraining")
        let shipped = try await b.ok("project.export", ["profile": "generic"])
        #expect(shipped.warnings.contains { $0.contains("motion.train") })
        try expectSame(b.file("Exports/generic/Export/motion/Run/Run.nmotion"), own.appending(path: "Run.nmotion"))
        #expect(try await b.ok("project.export", ["profile": "blender"]).ok)
        let blender = try tree(b.file("Exports/blender"))
        #expect(blender.contains { $0.hasSuffix(".glb") } && !blender.contains { $0.hasSuffix(".nmotion") }, "\(blender)")
        #expect(await b.jobs.asked.isEmpty)
        await b.project.close()
    }

    // MARK: Training, on two seconds of motion

    @Test func trainingWaitsAndMatchesTheToolsOwn() async throws {
        let b = try await Bench()
        try await b.tiny()
        let asked = try await b.ok("motion.train", ["motion": "Run"])
        #expect(asked.job == 1 && asked.warnings.contains { $0.contains("approval") })
        #expect(await b.project.assets().count == 1, "nothing is trained before a person agrees")
        #expect(await b.jobs.asked[0].lane == .gpu)

        let seen = Reports(), started = Date()
        let (asset, url) = try await b.train(["motion": "Run", "name": "Run fit"], seen: seen)
        print("trained in \(Date().timeIntervalSince(started)) s")
        #expect(!seen.errors.isEmpty && seen.progress == seen.progress.sorted() && seen.progress.last == 1)
        #expect(asset.kind == "motionrun")

        let source = b.folder.appending(path: "Run.nmotionproject"), own = b.folder.appending(path: "own")
        try FileManager.default.copyItem(at: b.file("Assets/Run.nmotionproject"), to: source)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        _ = try Engine.run(["train", source.path, "--out", own.appending(path: "Run fit.nmotion").path])
        _ = try Engine.run(["networks", source.path, "--out", own.appending(path: "Run fit Networks").path])
        for (format, name) in [("nmotion", "Run fit.nmotion"), ("networks", "Run fit Networks")] {
            _ = try await b.ok("motion.export", ["motion": "Run fit", "format": .string(format)])
            try expectSame(b.file("Exports/motion/\(name)"), own.appending(path: name))
        }
        _ = try await b.ok("motion.export", ["motion": "Run fit", "format": "metrics"])
        let lines = try String(contentsOf: b.file("Exports/motion/Run fit.metrics.jsonl"), encoding: .utf8).split(separator: "\n")
        #expect(lines.count == seen.errors.count)
        // The numbers behind the tool's `evaluate`, without its measured times.
        let theirs = try JSONDecoder().decode([String: Double].self, from: Data(Engine.run(["evaluate", source.path]).utf8)), run = try MotionRun(url)
        #expect(Set(theirs.keys) == Set(run.record.report.keys))
        let different = theirs.filter { run.record.report[$0.key] != $0.value }.keys.sorted()
        print("differs from evaluate: \(different)")
        #expect(different.allSatisfy { $0.lowercased().contains("micro") || $0.lowercased().contains("nano") || $0.lowercased().contains("us") || $0.lowercased().contains("time") }, "\(different)")

        // The record fits the project's run history, which the tool reads.
        var project = try MotionFile(source).project
        project.record(run.record)
        let read = try Project.read(project.encoded())
        #expect(read.history.first == run.record)
        #expect(try read.restoring(run.record).values == project.values)

        let facts = try await b.ok("motion.inspect", ["motion": "Run fit"]).result["facts"]
        #expect(facts?["samples"]?.intValue == lines.count)
        let shipped = try await b.ok("project.export", ["profile": "generic"])
        #expect(shipped.ok)
        try expectSame(b.file("Exports/generic/Export/motionrun/Run fit/Run fit.nmotion"), own.appending(path: "Run fit.nmotion"))
        await b.project.close()
    }

    /// A name only has to be unique within one kind, so a run is called like its project.
    @Test func aRunMayHaveTheNameOfItsProject() async throws {
        let b = try await Bench()
        try await b.tiny()
        let (run, _) = try await b.train(["motion": "Run"])
        #expect(run.name == "Run")
        let project = try #require(await b.project.assets().first { $0.kind == MotionModule.kindID })
        #expect(try await b.ok("motion.inspect", ["motion": "Run"]).result["asset"]?.stringValue == project.id)
        // Only a run has the training's numbers, so that format means the run.
        #expect(try await b.ok("motion.export", ["motion": "Run", "format": "metrics"]).result["origin"]?["sources"]?.arrayValue?.first?["sha256"]?.stringValue == run.sha256)
        #expect(await b.run("motion.train", ["motion": "Run"]).error?.code == "asset.exists")
        await b.project.close()
    }

    /// What a person says about their file when they make the asset stays with it through changes, training and exports.
    @Test func theOriginKeepsWhoseContentItIs() async throws {
        let b = try await Bench()
        try await b.tiny()
        let clips = b.folder.appending(path: "Clips")
        try FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)
        // A real clip: the tool's own motion as a file.
        _ = try await b.ok("motion.export", ["motion": "Run", "format": "bvh"])
        let made = try #require(samples(in: b.file("Exports/motion"), "bvh").first)
        try FileManager.default.copyItem(at: made, to: clips.appending(path: "Walk.bvh"))
        func note(_ path: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: b.file("Exports/\(path)"))) }
        for (name, use) in [("Said", "yes"), ("Quiet", nil)] as [(String, JSONValue?)] {
            var input: [String: JSONValue] = ["name": .string(name), "clips": .string(clips.path)]
            if let use { input["commercialUse"] = use; input["license"] = "CC0-1.0" }
            _ = try await b.ok("motion.create", .object(input))
            _ = try await b.ok("motion.set", ["motion": .string(name), "setting": "speed", "value": "0.9"])
            _ = try await b.ok("motion.export", ["motion": .string(name), "format": "nmotiondb"])
        }
        let said = try note("motion/Said.nmotiondb.origin.json"), quiet = try note("motion/Quiet.nmotiondb.origin.json")
        #expect(said["commercialUse"] == "yes" && said["licenses"]?.arrayValue?.first == ["part": "clips", "license": "CC0-1.0"], "\(said)")
        #expect(quiet["commercialUse"] == "unknown" && said["state"] == "current" && said["madeBy"]?["command"] == "motion.set")
        // A clip that may not be sold decides, whatever was said about all of them.
        try Data(#"{"motion":"Walk","commercialUse":"no"}"#.utf8).write(to: clips.appending(path: "Walk.origin.json"))
        _ = try await b.ok("motion.create", ["name": "Mixed", "clips": .string(clips.path), "commercialUse": "yes"])
        _ = try await b.ok("motion.export", ["motion": "Mixed", "format": "nmotiondb"])
        #expect(try note("motion/Mixed.nmotiondb.origin.json")["commercialUse"] == "no")

        // A finished run says the same, and a profile can also ask for the run itself.
        _ = try await b.ok("motion.train", ["motion": "Said", "name": "Trained"])
        let request = try #require(await b.jobs.asked.last)
        #expect(request.input["commercialUse"] == "yes" && request.input["license"] == "CC0-1.0")
        await b.project.close()
    }

    @Test func aProfileCanAskForTheWholeRun() async throws {
        let b = try await Bench()
        try await b.tiny()
        let (_, url) = try await b.train(["motion": "Run", "name": "Trained"])
        try FileManager.default.createDirectory(at: b.file("Profiles"), withIntermediateDirectories: true)
        let profile: JSONValue = ["name": "whole", "upAxis": "y", "units": "m", "normalY": "+y", "layout": "{name}", "formats": ["motionrun": ["source"]]]
        try profile.data().write(to: b.file("Profiles/whole.json"))
        let made = try await b.ok("project.export", ["profile": "whole"])
        let folder = b.file("Exports/whole/Export/Trained/Trained.motionrun")
        #expect(try tree(folder) == tree(url), "\(made.warnings)")
        let note = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: b.file("Exports/whole/Export/Trained/origin.json")))
        #expect(note["commercialUse"] == "yes" && note["licenses"] == [["part": .string("Motion generated by \(Studio.name)"), "license": "Apache-2.0"]], "\(note)")
        await b.project.close()
    }

    /// The tool adds optional fields without a new version number, so a file of a newer version opens here. Saving it must not drop them.
    @Test func fieldsOfANewerVersionAreNotDropped() async throws {
        let files = samples(in: examples, Studio.projectExtension)
        var levels = Set<String>()
        for file in files {
            levels.formUnion(try checkUnknownFields(in: MotionFile(file).history.current, file.lastPathComponent) { try Project.read($0).encoded() })
        }
        #expect(files.count >= 3 && levels.contains("") && levels.count >= 2, "\(files.count) files, \(levels.sorted())")

        let b = try await Bench()
        let newer = b.folder.appending(path: "Newer.\(Studio.projectExtension)")
        try JSONDecoder().decode(JSONValue.self, from: Project().encoded()).adding("addedLater", ["amount": 0.5]).data().write(to: newer)
        _ = try await b.ok("motion.create", ["name": "Newer", "from": .string(newer.path)])
        let stored = b.file("Assets/Newer.\(Studio.projectExtension)")
        #expect(try Data(contentsOf: stored) == Data(contentsOf: newer))
        for dry in [true, false] {
            let error = await b.run("motion.set", ["motion": "Newer", "setting": "speed", "value": "0.9"], dry: dry).error
            #expect(error?.code == "asset.newerVersion" && error?.message.contains("addedLater") == true, "\(error as Any)")
        }
        #expect(try Data(contentsOf: stored) == Data(contentsOf: newer))
        await b.project.close()
    }

    /// Hours of training must not be lost because of a file that the result can do without.
    @Test func whatIsTrainedStays() async throws {
        let b = try await Bench()
        try await b.tiny()
        _ = try await b.ok("motion.train", ["motion": "Run", "name": "Late"])
        let request = try #require(await b.jobs.asked.last), folder = "Late.motionrun/"
        // The manifest is the last thing that a run needs.
        let blocked = try await b.work(request, once: folder + MotionRun.manifestName, blocked: [folder + MotionRun.metricsName])
        let missing = blocked.result["warnings"]?.arrayValue?.compactMap(\.stringValue) ?? []
        #expect(missing.count == 1 && missing[0].contains("training steps"), "\(missing)")
        #expect(try MotionRun(blocked.file).has("networks") && !MotionRun(blocked.file).has("metrics"))

        let late = try await b.work(request, once: folder + MotionRun.manifestName, stop: true)
        #expect(try tree(late.file) == [MotionRun.modelName, MotionRun.recordName, MotionRun.manifestName].sorted())
        #expect(late.result["warnings"]?.arrayValue?.count == 2)
        let asset = try await b.project.add(staged: late.file, name: "Late", kind: request.resultKind, tool: request.tool,
                                            origin: Origin(command: request.command, settings: request.input, sources: request.sources), caller: .cli)
        #expect(await b.run("motion.export", ["motion": .string(asset.id), "format": "metrics"]).error?.code == "motion.notInRun")
        _ = try await b.ok("motion.export", ["motion": .string(asset.id)])
        await b.project.close()
    }

    @Test func stoppingLeavesNoRun() async throws {
        let b = try await Bench()
        try await b.tiny()
        _ = try await b.ok("motion.train", ["motion": "Run"])
        let request = await b.jobs.asked[0]
        await #expect(throws: CancellationError.self) { _ = try await b.work(request, stopAfter: 1) }
        #expect(await b.project.assets().count == 1)
        await b.project.close()
    }

    /// The whole way: ask, wait, approve, a process of its own, and the result in the project.
    @Test func worksInAWorkerProcess() async throws {
        let b = try await Bench()
        try await b.tiny()
        let worker = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appending(path: "MotionTestWorker")
        let center = JobCenter(projectRoot: b.project.root, workerExecutable: worker)
        let asked = await b.run("motion.train", ["motion": "Run", "name": "Trained", "conditioned": true], jobs: center)
        let id = try #require(asked.job, "\(asked.error as Any)")
        try await Task.sleep(for: .seconds(1))
        #expect(try await center.job(id).state == .waitingForApproval)
        _ = try await center.approve(id)
        var status = try await center.job(id)
        for _ in 0..<600 where !status.state.isFinished {
            try await Task.sleep(for: .milliseconds(200))
            status = try await center.job(id)
        }
        #expect(status.state == .done, "\(status.log)")
        let added = try await center.settle(into: b.project)
        #expect(added.map(\.name) == ["Trained"])
        #expect(try MotionRun(b.project.url(of: #require(added.first))).manifest.conditionedFit)
        await b.project.close()
    }
}

private final class Marker {}

private extension Bench {
    /// The tool's generated motion, cut to two seconds.
    func tiny() async throws {
        _ = try await ok("motion.create", ["name": "Run"])
        _ = try await ok("motion.set", ["motion": "Run", "setting": "clip.1.trim", "value": "0-119"])
    }
}

/// A project file without its name and the random ids of its clips.
private func unnamed(_ url: URL) throws -> JSONValue {
    func strip(_ v: JSONValue) -> JSONValue {
        switch v {
        case .object(let o): .object(o.filter { !["id", "primaryClipID"].contains($0.key) }.mapValues(strip))
        case .array(let a): .array(a.map(strip))
        default: v
        }
    }
    guard case .object(var fields) = strip(try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url))) else { throw CocoaError(.fileReadCorruptFile) }
    fields["name"] = nil
    return .object(fields)
}

private func expectSame(_ ours: URL, _ theirs: URL, _ at: SourceLocation = #_sourceLocation) throws {
    guard try theirs.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
        let same = try Data(contentsOf: ours) == Data(contentsOf: theirs)
        #expect(same, "\(ours.lastPathComponent)", sourceLocation: at)
        return
    }
    #expect(try tree(ours) == tree(theirs), sourceLocation: at)
    for file in try tree(theirs) { try expectSame(ours.appending(path: file), theirs.appending(path: file), at) }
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
