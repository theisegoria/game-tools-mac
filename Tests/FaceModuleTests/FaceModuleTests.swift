import FaceAnimationStudioKit
import Foundation
import GTCore
import ImageIO
import Testing
@testable import FaceModule

private let line = examples.appending(path: "Closures.speech-info.json")
private let s11 = examples.appending(path: "S11.glb"), sorrel = examples.appending(path: "Sorrel.gltf")

@Suite(.serialized) struct FaceModuleTests {
    @Test func commandListIsSound() {
        let registry = CommandRegistry(modules: [FaceModule.self])
        #expect(registry.problems(plainText: ["face.export.profile", "face.export.name"]) == [])
        #expect(registry.commands.map(\.name) == ["face.check", "face.create", "face.export", "face.inspect", "face.preview", "face.set"])
        #expect(FaceModule.jobRunners.isEmpty, "the tool trains nothing")
        #expect(FaceModule.descriptor.toolVersion == Studio.version)
    }

    @Test func createSetUndo() async throws {
        let b = try await Bench()
        let made = try await b.ok("face.create", ["name": "Hello"])
        let path = b.file("Assets/Hello.faceproject"), original = try Data(contentsOf: path)
        #expect(try made.outputs == [OutputFile(path: "Assets/Hello.faceproject", size: original.count, sha256: FileHash.sha256(of: path))])
        #expect(try await b.ok("face.set", ["faceProject": "Hello", "setting": "intensity", "value": "0.4"]).result["changed"] == true)
        #expect(try Project.read(Data(contentsOf: path))["intensity"] == 0.4)
        #expect(try await b.project.undo() != nil)
        #expect(try Data(contentsOf: path) == original)
        #expect(try await b.project.redo() != nil)

        for (setting, value) in [("emotion", "angry"), ("language", "ja"), ("seed", "77"), ("pose.E.jawOpen", "0.9")] {
            #expect(try await b.ok("face.set", ["faceProject": "Hello", "setting": .string(setting), "value": .string(value)]).result["changed"] == true, "\(setting)")
        }
        let project = try FaceFile(path).project
        #expect(project["seed"] == 77 && project.language == "ja" && project.poseEdits?["E"]?["jawOpen"] == 0.9)
        #expect(FaceModule.emotion(of: project) == "angry")
        let same = try await b.ok("face.set", ["faceProject": "Hello", "setting": "emotion", "value": "angry"])
        #expect(same.result["changed"] == false && same.outputs.isEmpty)
        #expect(try await b.ok("face.set", ["faceProject": "Hello", "setting": "pose.E.jawOpen", "value": "default"]).result["before"]?.doubleValue == 0.9)
        #expect(try FaceFile(path).project.poseEdits?["E"] == nil)
        await b.project.close()
    }

    @Test func filesOpenBothWays() async throws {
        let b = try await Bench()
        let source = examples.appending(path: "History.faceproject")
        _ = try await b.ok("face.create", ["name": "Old", "from": .string(source.path)])
        let path = b.file("Assets/Old.faceproject")
        #expect(try Data(contentsOf: path) == Data(contentsOf: source))
        let before = try HistoryTimeline(data: Data(contentsOf: path), tool: Studio.cli)
        _ = try await b.ok("face.set", ["faceProject": "Old", "setting": "blink", "value": "31"])
        // Our file, read by the tool's library.
        var after = try HistoryTimeline(data: Data(contentsOf: path), tool: Studio.cli)
        try after.verify()
        #expect(after.enrolled && after.undoName == "Set blink" && after.cursor == before.cursor + 1)
        try after.undo()
        #expect(after.current == before.current)

        // Changed by the tool's library, and back.
        var project = try FaceFile(path).project
        project["gaze"] = 0.2
        let edited = b.folder.appending(path: "Edited.faceproject")
        try project.encoded().write(to: edited)
        _ = try await b.ok("face.create", ["name": "Back", "from": .string(edited.path)])
        #expect(try FaceFile(b.file("Assets/Back.faceproject")).project == project)

        _ = try await b.ok("face.create", ["name": "Sample", "from": .string(examples.appending(path: "Sample.faceproject").path)])
        for name in ["Old", "Back", "Sample"] {
            #expect(try await b.ok("face.check", ["faceProject": .string(name)]).result["track"]?.stringValue?.hasPrefix("FTRK") == true)
        }
        await b.project.close()
    }

    /// A project made here gives the same track as the tool's `bake` from the same files.
    /// The tool adds optional fields without a new version number, so a file of a newer version opens here. Saving it must not drop them.
    @Test func fieldsOfANewerVersionAreNotDropped() async throws {
        let files = samples(in: examples, Studio.projectExtension)
        var levels = Set<String>()
        for file in files {
            levels.formUnion(try checkUnknownFields(in: FaceFile(file).history.current, file.lastPathComponent) { try Project.read($0).encoded() })
        }
        #expect(files.count >= 2 && levels.contains("") && levels.count >= 2, "\(files.count) files, \(levels.sorted())")

        let b = try await Bench()
        let newer = b.folder.appending(path: "Newer.\(Studio.projectExtension)")
        try JSONDecoder().decode(JSONValue.self, from: Project().encoded()).adding("addedLater", ["amount": 0.5]).data().write(to: newer)
        _ = try await b.ok("face.create", ["name": "Newer", "from": .string(newer.path)])
        let stored = b.file("Assets/Newer.\(Studio.projectExtension)")
        #expect(try Data(contentsOf: stored) == Data(contentsOf: newer))
        for dry in [true, false] {
            let error = await b.run("face.set", ["faceProject": "Newer", "setting": "intensity", "value": "0.4"], dry: dry).error
            #expect(error?.code == "asset.newerVersion" && error?.message.contains("addedLater") == true, "\(error as Any)")
        }
        #expect(try Data(contentsOf: stored) == Data(contentsOf: newer))
        await b.project.close()
    }

    @Test func createMatchesTheToolsBake() async throws {
        let b = try await Bench()
        let voice = b.folder.appending(path: "voice.wav"), arc = b.folder.appending(path: "arc.txt")
        try pcm(seconds: 1.58).write(to: voice)
        let sentences = "I am so happy! This is terrible."
        try sentences.write(to: arc, atomically: true, encoding: .utf8)
        let style = examples.appending(path: "Performance.facestyle").path, targets = examples.appending(path: "Moving.targets.json").path
        let reactions = b.folder.appending(path: "reactions.json")
        try JSONEncoder().encode([ReactionCue(.flinch, time: 0.2, intensity: 0.8)]).write(to: reactions)

        let cases: [(String, [String: JSONValue], [String])] = [
            ("Plain", [:], []),
            ("Styled", ["style": .string(style), "seed": 9, "emotion": "fear"], ["--style", style, "--seed", "9", "--emotion", "fear"]),
            ("Looking", ["targets": .string(targets), "reactions": .string(reactions.path)], ["--targets", targets, "--reactions", reactions.path]),
            ("Arc", ["sentences": .string(sentences), "language": "en"], ["--arc-text", arc.path, "--arc-language", "en"]),
            ("Spoken", ["speech": .string(voice.path)], ["--audio", voice.path]),
        ]
        for (name, extra, arguments) in cases {
            _ = try await b.ok("face.create", .object(["name": .string(name), "line": .string(line.path)].merging(extra) { $1 }))
            _ = try await b.ok("face.export", ["faceProject": .string(name)])
            let own = b.folder.appending(path: "\(name).facetrack")
            _ = try Engine.run(["bake", line.path] + arguments + ["--out", own.path])
            try expectSame(b.file("Exports/face/\(name).facetrack"), own)
        }

        // Kana, as the tool's `kana` command times it.
        _ = try await b.ok("face.create", ["name": "Kana", "kana": "こんにちわ、みな'さん。", "duration": 2])
        let timed = try KanaTiming.line(kana: "こんにちわ、みな'さん。", timing: .duration(2))
        #expect(try FaceFile(b.file("Assets/Kana.faceproject")).project.input == timed)
        _ = try await b.ok("face.check", ["faceProject": "Kana"])
        _ = try await b.ok("face.set", ["faceProject": "Looking", "setting": "gaze.dwell", "value": "0.5"])
        _ = try await b.ok("face.set", ["faceProject": "Arc", "setting": "sentenceText", "value": "false"])
        await b.project.close()
    }

    @Test func voiceFilesOfNPCVoiceAreRefusedClearly() async throws {
        let b = try await Bench()
        let wave = b.folder.appending(path: "line.wav"), project = b.folder.appending(path: "Talk.npcproj")
        try pcm(seconds: 1.58, float: true).write(to: wave)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        for input in [["name": "A", "line": .string(line.path), "speech": .string(wave.path)], ["name": "A", "line": .string(project.path)],
                      ["name": "A", "from": .string(project.path)], ["name": "A", "speech": .string(project.path)]] as [JSONValue] {
            let error = await b.run("face.create", input).error
            #expect(error?.code == "face.voiceNotSupported", "\(error as Any)")
            #expect(error?.message.contains("cannot open NPCVoice's voice files yet") == true && error?.next?.contains("--line") == true)
        }
        #expect(!VoiceFile.hasFloatSamples(pcm(seconds: 0.1)) && !VoiceFile.hasFloatSamples(Data("RIFF".utf8)) && !VoiceFile.hasFloatSamples(Data()))
        #expect(await b.project.assets().isEmpty)
        await b.project.close()
    }

    /// The origin file says as much as the one of project.export.
    @Test func exportsSayWhereTheyComeFrom() async throws {
        let b = try await Bench()
        _ = try await b.ok("face.create", ["name": "Hello", "line": .string(line.path)])
        let asset = try await b.project.asset("Hello")
        for (format, data) in [("facetrack", JSONValue.object(["facetrack": ["upAxis": "y"]])), ("glb", nil)] {
            let note = try await b.ok("face.export", ["faceProject": "Hello", "format": .string(format)]).result["origin"]
            checkOrigin(note, of: asset, by: FaceModule.descriptor)
            #expect(note?["data"] == data, "\(format)")
        }
        await b.project.close()
    }

    @Test func dryRunsWriteNothing() async throws {
        let b = try await Bench()
        #expect(await b.run("face.create", ["name": "Hello", "line": .string(line.path)], dry: true).ok)
        #expect(await b.project.assets().isEmpty)
        _ = try await b.ok("face.create", ["name": "Hello"])
        let before = try tree(b.project.root)
        for (name, input) in [("face.set", ["faceProject": "Hello", "setting": "jaw", "value": "0.5"]), ("face.preview", ["faceProject": "Hello"]),
                              ("face.export", ["faceProject": "Hello"]), ("face.export", ["faceProject": "Hello", "format": "glb", "head": "s11"])] as [(String, JSONValue)] {
            let answer = await b.run(name, input, dry: true)
            #expect(answer.ok && answer.outputs.isEmpty, "\(name): \(answer.error as Any)")
        }
        #expect(try tree(b.project.root) == before)
        await b.project.close()
    }

    /// Numbers in answers are written the way they have to be typed. This only finds a fault on a Mac whose region writes 0,05.
    @Test func numbersAreWrittenAsTheyAreTyped() {
        var project = Project()
        project.gazeTargets = []
        #expect { try FaceSettings.apply("gaze.dwell", "99", to: &project) } throws: {
            ($0 as? CommandError)?.message.contains("0.05 to 60") == true
        }
    }

    @Test func badInputIsUsage() async throws {
        let b = try await Bench()
        _ = try await b.ok("face.create", ["name": "Hello"])
        let bad = b.folder.appending(path: "bad.json"), badHead = b.folder.appending(path: "bad.glb"), text = b.folder.appending(path: "notes.txt")
        for url in [bad, badHead, text] { try Data("{}".utf8).write(to: url) }
        func set(_ setting: String, _ value: String) -> JSONValue { ["faceProject": "Hello", "setting": .string(setting), "value": .string(value)] }
        let cases: [(String, JSONValue, String)] = [
            ("face.set", set("intensity", "99"), "usage.outOfRange"),
            ("face.set", set("intensity", "nan"), "usage.wrongType"),
            ("face.set", set("seed", "1.5"), "usage.wrongType"),
            ("face.set", set("emotion", "bored"), "usage.badChoice"),
            ("face.set", set("language", "fr"), "usage.badChoice"),
            ("face.set", set("colour", "1"), "usage.unknownSetting"),
            ("face.set", set("gaze.dwell", "1"), "usage.notUsed"),
            ("face.set", set("gaze.nothing", "1"), "usage.unknownSetting"),
            ("face.set", set("sentenceText", "true"), "usage.notUsed"),
            ("face.set", set("pose.E.nothing", "1"), "usage.badChoice"),
            ("face.set", set("pose.nothing.jawOpen", "1"), "usage.badChoice"),
            ("face.set", set("pose.E.jawOpen", "2"), "usage.outOfRange"),
            ("face.create", ["name": "a/b"], "usage.badName"),
            ("face.create", ["name": "Hello"], "asset.exists"),
            ("face.create", ["name": "New", "line": .string(bad.path)], "usage.badFile"),
            ("face.create", ["name": "New", "line": .string(text.path)], "usage.wrongFile"),
            ("face.create", ["name": "New", "from": .string(bad.path)], "usage.wrongFile"),
            ("face.create", ["name": "New", "speech": .string(text.path)], "usage.badFile"),
            ("face.create", ["name": "New", "style": .string(bad.path)], "usage.badFile"),
            ("face.create", ["name": "New", "duration": 2], "usage.notUsed"),
            ("face.create", ["name": "New", "language": "ja"], "usage.notUsed"),
            ("face.create", ["name": "New", "kana": "hello"], "usage.badKana"),
            ("face.create", ["name": "New", "kana": "は", "line": .string(line.path)], "usage.notUsed"),
            ("face.export", ["faceProject": "Hello", "head": "s11"], "usage.notUsed"),
            ("face.export", ["faceProject": "Hello", "format": "glb", "lipContact": "fitted"], "usage.notUsed"),
            ("face.export", ["faceProject": "Hello", "format": "glb", "head": "s11", "rig": .string(sorrel.path)], "usage.notUsed"),
            ("face.export", ["faceProject": "Hello", "format": "glb", "rig": .string(badHead.path)], "usage.badHead"),
            ("face.export", ["faceProject": "Hello", "format": "glb", "rig": .string(text.path)], "usage.wrongFile"),
            ("face.preview", ["faceProject": "Hello", "view": "channels", "head": "sorrel"], "usage.notUsed"),
        ]
        for (name, input, code) in cases {
            let answer = await b.run(name, input)
            #expect(answer.error?.code == code, "\(name) \(input): \(answer.error as Any)")
        }
        #expect(await b.project.assets().count == 1)
        await b.project.close()
    }

    /// The ranges here are written out, since the tool only says "Invalid gaze settings."
    @Test func gazeRangesAreTheTools() async throws {
        let b = try await Bench()
        _ = try await b.ok("face.create", ["name": "Look", "targets": .string(examples.appending(path: "Moving.targets.json").path)])
        for (name, low, high) in [("pursuit", 1, 180), ("catchUp", 0.1, 90), ("headThreshold", 0, 90), ("eyeLimit", 1, 35), ("dwell", 0.05, 60), ("glanceProbability", 0, 1),
                                  ("salienceWeight", 0, 10), ("baseDuration", 0.005, 0.25), ("peakSpeed", 50, 2000)] as [(String, Double, Double)] {
            for value in [low, high] { _ = try await b.ok("face.set", ["faceProject": "Look", "setting": .string("gaze.\(name)"), "value": .string("\(value)")]) }
            #expect(await b.run("face.set", ["faceProject": "Look", "setting": .string("gaze.\(name)"), "value": .string("\(high * 1.01)")]).error?.code == "usage.outOfRange")
        }
        await b.project.close()
    }

    @Test func previewShowsTheFace() async throws {
        let b = try await Bench()
        _ = try await b.ok("face.create", ["name": "Hello", "line": .string(line.path)])
        var seen = Set<String>()
        for (view, head) in [("face", "mask"), ("visemes", "mask"), ("channels", "mask"), ("face", "sorrel"), ("face", "s11")] {
            let made = try await b.ok("face.preview", ["faceProject": "Hello", "view": .string(view), "head": .string(head), "maxPixel": 256])
            let output = try #require(made.outputs.first)
            // The channels are flat bars in two colors.
            #expect(try colors(b.file(output.path), side: 256) > (view == "channels" ? 2 : 10), "\(view) \(head)")
            seen.insert(output.sha256)
            if head == "s11" { #expect("\(made.result["licenses"] as Any)".contains("FaceNinja")) }
            if let folder = ProcessInfo.processInfo.environment["GT_PICTURE_DIR"] {
                try Data(contentsOf: b.file(output.path)).write(to: URL(fileURLWithPath: folder).appending(path: "face-\(view)-\(head).png"))
            }
        }
        #expect(seen.count == 5)
        await b.project.close()
    }

    /// Every format, byte for byte as the tool writes it.
    @Test func exportsMatchTheToolsOwn() async throws {
        let b = try await Bench()
        _ = try await b.ok("face.create", ["name": "Hello", "line": .string(line.path)])
        _ = try await b.ok("face.set", ["faceProject": "Hello", "setting": "emotion", "value": "happy"])
        let source = b.file("Assets/Hello.faceproject"), own = b.folder.appending(path: "own")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        for format in ["facetrack", "json", "csv", "gltf", "glb"] {
            let theirs = own.appending(path: "Hello.\(format)")
            try Engine.exportProject(at: source, to: theirs)
            let made = try await b.ok("face.export", ["faceProject": "Hello", "format": .string(format)])
            #expect(made.outputs.map(\.path).sorted() == ["Exports/face/Hello.\(format)", "Exports/face/Hello.\(format).origin.json"])
            #expect(made.result["origin"]?["licenses"] == [])
            try expectSame(b.file("Exports/face/Hello.\(format)"), theirs)
        }
        let style = own.appending(path: "Hello.facestyle")
        try FaceStyle(project: FaceFile(source).project).save(to: style)
        _ = try await b.ok("face.export", ["faceProject": "Hello", "format": "facestyle"])
        try expectSame(b.file("Exports/face/Hello.facestyle"), style)
        #expect(await b.run("face.export", ["faceProject": "Hello"]).error?.code == "export.exists")

        // Heads, as the command line's `convert` makes them from the track.
        let track = own.appending(path: "Hello.facetrack").path
        for (name, input, arguments) in [
            ("Fitted", ["head": "s11"], [s11.path, "--lip-contact", "fitted", "--blink-contact", "fitted"]),
            ("Plain", ["head": "s11", "lipContact": "source", "blinkContact": "source"], [s11.path]),
            ("Fox", ["head": "sorrel"], [sorrel.path]), ("Own", ["rig": .string(sorrel.path)], [sorrel.path]),
        ] as [(String, [String: JSONValue], [String])] {
            _ = try await b.ok("face.export", .object(["faceProject": "Hello", "format": "glb", "name": .string(name)].merging(input) { $1 }))
            let theirs = own.appending(path: "\(name).glb")
            _ = try Engine.run(["convert", track, "--rig"] + arguments + ["--out", theirs.path])
            try expectSame(b.file("Exports/face/\(name).glb"), theirs)
        }
        await b.project.close()
    }

    @Test func theSampleHeadCarriesItsCredit() async throws {
        // The words are the tool's own, with the links written out.
        let notices = try String(contentsOf: examples.deletingLastPathComponent().appending(path: "THIRD_PARTY_NOTICES.md"), encoding: .utf8)
        let plain = notices.replacing(/\[([^\]]+)\]\((http[^)]+)\)/) { "\($0.1) (\($0.2))" }.replacing(/\[([^\]]+)\]\([^)]+\)/) { "\($0.1)" }
        for sentence in S11Credit.sentences { #expect(plain.contains(sentence.dropLast()), "\(sentence)") }
        #expect(FaceModule.descriptor.licenseNotes == [S11Credit.text])

        let b = try await Bench()
        _ = try await b.ok("face.create", ["name": "Hello", "line": .string(line.path)])
        func credited(_ value: JSONValue?) -> Bool {
            guard case .array(let all)? = value else { return false }
            return all.contains { $0["license"]?.stringValue?.contains("FaceNinja (https://faceninja.net/), under CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/)") == true }
        }
        let made = try await b.ok("face.export", ["faceProject": "Hello", "format": "glb", "head": "s11"])
        #expect(made.outputs.map(\.path).sorted() == ["Exports/face/Hello.glb", "Exports/face/Hello.glb.S11-LICENSE.txt", "Exports/face/Hello.glb.origin.json"])
        try expectSame(b.file("Exports/face/Hello.glb.S11-LICENSE.txt"), examples.appending(path: "S11-LICENSE.txt"))
        let note = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: b.file("Exports/face/Hello.glb.origin.json")))
        #expect(note == made.result["origin"] && credited(note["licenses"]) && note["commercialUse"] == "unknown")

        // The same head given as a person's own file, and an animated head that came from it.
        for (name, rig) in [("Same", s11), ("Again", b.file("Exports/face/Hello.glb"))] {
            let answer = await b.run("face.export", ["faceProject": "Hello", "format": "glb", "name": .string(name), "rig": .string(rig.path)])
            if name == "Again", answer.error != nil { print("an exported head as a rig: \(answer.error!.message)"); continue }
            #expect(credited(answer.result["origin"]?["licenses"]) && answer.outputs.count == 3, "\(name) \(answer.error as Any)")
        }
        let fox = try await b.ok("face.export", ["faceProject": "Hello", "format": "glb", "head": "sorrel", "name": "Fox"])
        #expect(!credited(fox.result["origin"]?["licenses"]) && "\(fox.result)".contains("Apache-2.0") && fox.outputs.count == 2)

        // project.export takes the same way, with a profile that asks for the heads.
        try Data(#"{"name":"heads","upAxis":"z","units":"m","normalY":"+y","formats":{"face":["facetrack","s11","sorrel","source"]},"layout":"{kind}/{name}"}"#.utf8)
            .write(to: b.folder.appending(path: "heads.json"))
        let store = b.file("Profiles")
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: b.folder.appending(path: "heads.json"), to: store.appending(path: "heads.json"))
        let shipped = try await b.ok("project.export", ["profile": "heads"])
        let files = try tree(b.file("Exports/heads"))
        #expect(shipped.warnings.filter { $0.contains("upAxis y") }.count == 1 && shipped.warnings.contains { $0.contains("the facetrack export") }, "\(shipped.warnings)")
        for end in ["Hello-s11.glb", "Hello-s11.S11-LICENSE.txt", "Hello-sorrel.glb", "Hello.facetrack", "Hello.faceproject"] { #expect(files.contains { $0.hasSuffix(end) }, "\(end) \(files)") }
        let origins = try files.filter { $0.hasSuffix(".json") }.map { try String(contentsOf: b.file("Exports/heads").appending(path: $0), encoding: .utf8) }
        #expect(origins.contains { $0.contains("faceninja.net") && $0.contains("S-11 sample head") }, "\(files)")
        await b.project.close()
    }

    @Test func profilesKnowTheFace() async throws {
        let b = try await Bench()
        _ = try await b.ok("face.create", ["name": "Hello", "line": .string(line.path)])
        _ = try await b.ok("project.export", ["profile": "generic"])
        _ = try await b.ok("project.export", ["profile": "blender"])
        let generic = try tree(b.file("Exports/generic")), blender = try tree(b.file("Exports/blender"))
        #expect(generic.contains { $0.hasSuffix("Hello.facetrack") } && generic.contains { $0.hasSuffix("Hello.glb") }, "\(generic)")
        #expect(blender.contains { $0.hasSuffix("Hello.glb") } && !blender.contains { $0.hasSuffix(".facetrack") }, "\(blender)")
        await b.project.close()
    }
}

/// A quiet tone as a 24 kHz mono WAV: 16-bit, or 32-bit float as NPCVoice writes it.
private func pcm(seconds: Double, float: Bool = false) -> Data {
    let count = Int(seconds * 24000), width = float ? 4 : 2
    func number<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    var data = Data("RIFF".utf8) + number(UInt32(36 + count * width)) + Data("WAVEfmt ".utf8) + number(UInt32(16)) + number(UInt16(float ? 3 : 1)) + number(UInt16(1))
    data += number(UInt32(24000)) + number(UInt32(24000 * width)) + number(UInt16(width)) + number(UInt16(width * 8)) + Data("data".utf8) + number(UInt32(count * width))
    for i in 0..<count {
        let value = 0.2 * sin(Double(i) * 2 * .pi * 180 / 24000) * (0.5 + 0.5 * sin(Double(i) / 3000))
        data += float ? number(Float(value).bitPattern) : number(Int16(value * 32767))
    }
    return data
}

private func expectSame(_ ours: URL, _ theirs: URL, _ at: SourceLocation = #_sourceLocation) throws {
    let same = try Data(contentsOf: ours) == Data(contentsOf: theirs)
    #expect(same, "\(ours.lastPathComponent)", sourceLocation: at)
}

private func colors(_ url: URL, side: Int) throws -> Int {
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(image.width == side && image.height == side)
    let data = try #require(image.dataProvider?.data as Data?), step = image.bitsPerPixel / 8
    var seen = Set<Data>()
    for y in 0..<side { for x in 0..<side { let at = y * image.bytesPerRow + x * step; seen.insert(data[at..<at + 3]) } }
    return seen.count
}
