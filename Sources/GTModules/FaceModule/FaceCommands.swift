import FaceAnimationStudioKit
import Foundation
import GTCore

extension FaceModule {
    /// Not "face": the app shows a field's name, and in Voxel Octree Baker that word is the side of a mesh.
    private static let faceField = Field("faceProject", .asset, "The face project", required: true, position: 0)

    // MARK: Create

    static let create = Command(
        name: "face.create", summary: "Make a face project from a timed line of speech or a kana reading, or copy in an existing .faceproject file",
        input: Schema([
            Field("name", .string, "Name of the new asset", required: true, position: 0),
            Field("line", .inputPath, "A speech-info .json file with the times of the sounds; the tool's sample line if left out", position: 1),
            Field("from", .inputPath, "A .faceproject file to copy, with its history"),
            Field("kana", .string, "A Japanese reading in kana to time without a recording"),
            Field("duration", .number, "Seconds for the whole kana line; 0.15 for each mora if left out", range: 0.001...600),
            Field("speech", .inputPath, "The spoken line as a 16-bit mono .wav at 24 kHz; NPCVoice's voice files do not open yet"),
            Field("style", .inputPath, "A .facestyle file"),
            Field("targets", .inputPath, "A .json file with things to look at"),
            Field("reactions", .inputPath, "A .json file with timed reactions"),
            Field("sentences", .string, "The spoken sentences, which let the emotion rise and fall"),
            Field("language", .choice(["en", "ja"]), "The language of the sentences"),
            Field("emotion", .choice(Engine.emotions), "The emotion; the line's own, or neutral, if left out"),
            Field("seed", .int, "Another number gives other blinks and glances", range: 0...65535),
        ]),
        output: Schema([Field("asset", .string, "Its id"), Field("facts", .object, "What is in it")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let name = try plainName(input["name"]?.stringValue ?? "", "name")
        guard !FileManager.default.fileExists(atPath: project.root.appending(path: "Assets/\(name).\(Studio.projectExtension)").path) else {
            throw CommandError("asset.exists", "There is already a face project named \"\(name)\".", next: "Choose another name.")
        }
        func path(_ key: String) -> URL? { input[key]?.stringValue.map { URL(filePath: $0) } }
        func given(_ key: String) -> Bool { input[key].map { $0 != .null } ?? false }
        var settings: [String: JSONValue] = [:]
        for key in ["line", "from", "speech", "style", "targets", "reactions"] { if let url = path(key) { settings[key] = .string(url.lastPathComponent) } }
        for key in ["kana", "duration", "sentences", "language", "emotion", "seed"] where given(key) { settings[key] = input[key] }

        let data: Data, file: FaceFile
        var warnings: [String] = []
        if let from = path("from") {
            if let other = settings.keys.filter({ $0 != "from" }).sorted().first {
                throw CommandError("usage.notUsed", "from copies a whole project, so \(other) has no effect.", next: "Leave one out.")
            }
            try refuseVoiceProject(from)
            guard from.pathExtension.lowercased() == Studio.projectExtension else {
                throw CommandError("usage.wrongFile", "\(from.lastPathComponent) is not a .\(Studio.projectExtension) file.", next: "Pass --line for a speech-info file.")
            }
            file = try FaceFile(from)
            data = try Data(contentsOf: from)
            warnings += linkedFileWarnings(file.history.references.map(\.path))
        } else {
            if given("line"), given("kana") { throw CommandError("usage.notUsed", "Pass line or kana, not both.", next: "Leave one out.") }
            if given("duration"), !given("kana") { throw CommandError("usage.notUsed", "duration only belongs to --kana.", next: "Leave it out.") }
            if given("language"), !given("sentences") { throw CommandError("usage.notUsed", "language only belongs to --sentences.", next: "Leave it out.") }
            var next = try start(line: path("line"), kana: input["kana"]?.stringValue, duration: input["duration"]?.doubleValue)
            // The same order as the tool's `bake`: the line's emotion, then the style, then what the person asked for.
            if let style = path("style") { next = try reading(style, "style") { try FaceStyle.applying($0, to: next) } }
            if let seed = input["seed"]?.intValue { next["seed"] = Double(seed) }
            if let emotion = input["emotion"]?.stringValue, let i = Engine.emotions.firstIndex(of: emotion) { next["emotion"] = Double(i) }
            if let targets = path("targets") { next.gazeTargets = try reading(targets, "targets") { try GazeSnapshot.read($0) } }
            if let reactions = path("reactions") { next.reactionCues = try reading(reactions, "reactions") { try ReactionCue.read($0) } }
            if let sentences = input["sentences"]?.stringValue { next.emotionText = EmotionText(sentences) }
            if let language = input["language"]?.stringValue { next.language = language }
            if let speech = path("speech") {
                try refuseVoiceProject(speech)
                next = try reading(speech, "speech") { wave in
                    if VoiceFile.hasFloatSamples(wave) { throw voiceError(speech, "is a WAV with 32-bit float samples, the kind NPCVoice saves") }
                    return try Engine.attachingSpeech(wave, named: speech.lastPathComponent, to: next)
                }
            }
            next.name = name
            do {
                _ = try Engine.Session(next)
                data = try FaceFile(new: next).history.encoded()
                file = try FaceFile(data: data)
            } catch { throw invalid(error) }
        }
        if context.dryRun { return CommandOutput(.object(["facts": facts(file)]), warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: "\(name).\(Studio.projectExtension)")
        try data.write(to: staged, options: .withoutOverwriting)
        let asset = try await project.add(staged: staged, name: name, kind: kindID, tool: toolID,
                                          origin: Origin(command: "face.create", settings: .object(settings)), caller: context.caller)
        return CommandOutput(.object(["asset": .string(asset.id), "facts": facts(try FaceFile(project.url(of: asset)))]),
                             outputs: [try readBack(asset, in: project)], warnings: warnings)
    }

    /// A project with its line and the emotion the line names, as the tool's `bake` starts.
    private static func start(line: URL?, kana: String?, duration: Double?) throws -> Project {
        var project = Project()
        if let line {
            try refuseVoiceProject(line)
            guard line.pathExtension.lowercased() == "json" else {
                throw CommandError("usage.wrongFile", "\(line.lastPathComponent) is not a speech-info file.", next: "Give a .json file. A recording goes with --speech.")
            }
            struct Mood: Decodable { let emotion: String? }
            project.input = try reading(line, "line") { data in
                let mood = try JSONDecoder().decode(Mood.self, from: data).emotion
                project["emotion"] = Double(mood.flatMap { Engine.emotions.firstIndex(of: $0) } ?? 0)
                var trial = project
                trial.input = data
                _ = try Engine.Session(trial)
                return data
            }
            project.inputName = line.lastPathComponent
        } else if let kana {
            do { project.input = try KanaTiming.line(kana: kana, timing: duration.map { .duration($0) } ?? .mora(0.15)) } catch {
                throw CommandError("usage.badKana", "The reading cannot be timed: \(error.localizedDescription)", next: "Use hiragana or katakana, with 、 and 。 for pauses.")
            }
            project.inputName = "Kana.speech-info.json"
            project.language = "ja"
        }
        return project
    }

    private static func reading<T>(_ url: URL, _ field: String, _ use: (Data) throws -> T) throws -> T {
        do { return try use(Data(contentsOf: url)) } catch let error as CommandError { throw error } catch {
            throw CommandError("usage.badFile", "\(url.lastPathComponent) cannot be used as \(field): \(error.localizedDescription)", next: "Look at the file, or leave \(field) out.")
        }
    }

    private static func refuseVoiceProject(_ url: URL) throws {
        if url.pathExtension.lowercased() == VoiceFile.projectExtension { throw voiceError(url, "is an NPCVoice project") }
    }

    private static func voiceError(_ url: URL, _ what: String) -> CommandError {
        CommandError("face.voiceNotSupported", "\(url.lastPathComponent) \(what). \(Studio.name) cannot open NPCVoice's voice files yet.",
                     next: "Pass the line's timing (.json) with --line, or a 16-bit mono WAV at 24 kHz with --speech.")
    }

    // MARK: Inspect and check

    static let inspect = Command(
        name: "face.inspect", summary: "Show the line, controls, cues and history of a face project",
        input: Schema([faceField]),
        output: Schema([Field("facts", .object, "What is in it"), Field("state", .string, "Whether the file is current")]), effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["faceProject"]?.stringValue, kinds: [kindID])
        return CommandOutput(.object(["asset": .string(asset.id), "facts": facts(try FaceFile(url)), "state": .string(state.rawValue)]), warnings: stateWarnings(asset, state))
    }

    static let check = Command(
        name: "face.check", summary: "Check that a face project opens, keeps a sound history and gives a face track the tool can read",
        input: Schema([faceField]),
        output: Schema([Field("duration", .number, "Seconds"), Field("phonemes", .int, "Sounds in the line"), Field("metrics", .object, "The numbers under the tool's viewport"),
                        Field("track", .string, "What the tool says about the exported track")]),
        effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["faceProject"]?.stringValue, kinds: [kindID])
        let file = try FaceFile(url)
        let folder = FileManager.default.temporaryDirectory.appending(path: "gametools-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try file.history.verifyPayloads { _ = try Project.read($0) }
            let session = try Engine.Session(file.project)
            let metrics = session.preview(mode: 0, time: 0.25).metrics
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let track = folder.appending(path: "Check.facetrack")
            try Engine.export(file.project, to: track)
            return CommandOutput(.object([
                "duration": .number(session.duration), "phonemes": .int(session.phonemes.count),
                "metrics": .object(Dictionary(metrics.map { ($0.0, .string($0.1)) }, uniquingKeysWith: { $1 })),
                "track": .string(try Engine.run(["inspect", track.path])),
            ]), warnings: stateWarnings(asset, state) + file.history.warnings)
        } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("face.checkFailed", "\"\(asset.name)\": \(error.localizedDescription)", next: "Run face.inspect, then fix it with face.set.")
        }
    }

    // MARK: Set

    static let set = Command(
        name: "face.set", summary: "Change one control, mouth shape or gaze setting of a face project",
        input: Schema([faceField,
                       Field("setting", .string, "Such as emotion, intensity, blink, language, gaze.pursuit or pose.E.jawOpen", required: true, position: 1),
                       Field("value", .string, "The new value; default puts a mouth shape back", required: true, position: 2)]),
        output: Schema([Field("before", .string, "The old value"), Field("changed", .bool, "False when it already had this value")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["faceProject"]?.stringValue, kinds: [kindID])
        guard state != .changedOutside else {
            throw CommandError("asset.changedOutside", "Another program changed \(asset.name).", next: "Accept the change first. Nothing was overwritten.")
        }
        let setting = input["setting"]?.stringValue ?? "", value = input["value"]?.stringValue ?? ""
        let file = try FaceFile(url)
        var next = file.project
        let before = try FaceSettings.apply(setting, value, to: &next)
        let changed = next != file.project
        let result: JSONValue = .object(["asset": .string(asset.id), "setting": .string(setting), "value": .string(value), "before": before, "changed": .bool(changed)])
        let data: Data
        do { data = try file.changed(to: next, step: "Set \(setting)"); _ = try Engine.Session(FaceFile(data: data).project) } catch { throw invalid(error) }
        let warnings = stateWarnings(asset, state)
        guard changed, !context.dryRun else { return CommandOutput(result, warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: url.lastPathComponent)
        try data.write(to: staged, options: .withoutOverwriting)
        let origin = Origin(command: "face.set", settings: .object(["setting": .string(setting), "value": .string(value)]), sources: asset.origin?.sources ?? [])
        let saved = try await project.replace(asset.id, staged: staged, origin: origin, caller: context.caller)
        return CommandOutput(result, outputs: [try readBack(saved, in: project)], warnings: warnings)
    }

    // MARK: Preview

    static let preview = Command(
        name: "face.preview", summary: "Make a small picture of one moment of a face project",
        input: Schema([faceField, Field("view", .choice(views), "face is the whole face, visemes moves only the mouth, channels shows all 52 values", default: "face"),
                       Field("head", .choice(FaceHead.names), "The tool's mask, or a sample head without its pictures", default: "mask"),
                       Field("time", .number, "Seconds into the line; a quarter of it if left out", range: 0...600),
                       Field("maxPixel", .int, "Longest side in pixels", default: 512, range: 16...1024)]),
        output: Schema([Field("view", .string, "What the picture shows"), Field("licenses", .list, "Credit to show beside the picture")]), effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["faceProject"]?.stringValue, kinds: [kindID])
        let view = input["view"]?.stringValue ?? "face", head = try FaceHead.named(input["head"]?.stringValue ?? "mask")
        if head != nil, view != "face" { throw CommandError("usage.notUsed", "A head only belongs to the face view.", next: "Leave head or view out.") }
        let png = try picture(try FaceFile(url).project, view: view, time: input["time"]?.doubleValue, head: head, maxPixel: input["maxPixel"]?.intValue ?? 512)
        let outputs = context.dryRun ? [] : [try savePreview(png, label: "\(asset.id)-\(head?.name ?? view)", project)]
        return CommandOutput(.object(["view": .string(view), "licenses": try JSONValue(encoding: head?.licenses ?? [])]), outputs: outputs, warnings: stateWarnings(asset, state))
    }

    // MARK: Export

    static let export = Command(
        name: "face.export", summary: "Write files a game or Blender can load from a face project",
        input: Schema([faceField,
                       Field("format", .choice(formats), "facetrack is the track for games; glb and gltf are an animated head; csv and json are tables; facestyle is the style alone", default: "facetrack"),
                       Field("head", .choice(FaceHead.names), "The head in a glb or gltf file: the tool's mask, or a sample head; mask if left out"),
                       Field("rig", .inputPath, "Your own .glb or .gltf head with the 52 named morph targets, in place of head"),
                       Field("lipContact", .choice(["fitted", "source"]), "fitted closes the lips of S-11 fully; source keeps the head's own shapes; fitted if left out"),
                       Field("blinkContact", .choice(["fitted", "source"]), "The same for the eyelids of S-11; fitted if left out"),
                       Field("profile", .string, "Folder inside Exports", default: "face"),
                       Field("name", .string, "Name of the file; the asset's name if left out")]),
        output: Schema([Field("file", .string, "Where it is"), Field("origin", .object, "Tool, sources and licenses")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let format = input["format"]?.stringValue ?? "facetrack"
        let (asset, url, state) = try await project.asset(input["faceProject"]?.stringValue, kinds: [kindID])
        let head = try chosenHead(input, format: format)
        var fit = head?.fit ?? .source
        for (key, part) in [("lipContact", \S11Fit.lips), ("blinkContact", \S11Fit.blinks)] {
            guard let value = input[key]?.stringValue else { continue }
            guard head?.rig.supportsS11Contact == true else {
                throw CommandError("usage.notUsed", "\(key) only belongs to the S-11 head.", next: "Leave it out, or pass --head s11.")
            }
            fit[keyPath: part] = value == "fitted"
        }
        let profile = try plainName(input["profile"]?.stringValue ?? "face", "profile")
        let stem = try plainName(input["name"]?.stringValue ?? asset.name, "name")
        let name = stem.lowercased().hasSuffix(".\(format)") ? stem : "\(stem).\(format)"
        let note = "\(name).origin.json", credit = "\(name).\(S11Credit.noticeName)", folder = "Exports/\(profile)"
        for file in [name, note] + (head?.needsCredit == true ? [credit] : []) where FileManager.default.fileExists(atPath: project.root.appending(path: "\(folder)/\(file)").path) {
            throw CommandError("export.exists", "\(folder)/\(file) already exists. Nothing is ever replaced.", next: "Pass --name with another name.")
        }
        // Hash and export the same content.
        let hash = try FileHash.sha256(of: url), file = try FaceFile(url)
        var settings: [String: JSONValue] = ["format": .string(format)]
        if format == "glb" || format == "gltf" { settings["head"] = .string(head?.name ?? "mask") }
        if head?.rig.supportsS11Contact == true {
            settings["lipContact"] = .string(fit.lips ? "fitted" : "source")
            settings["blinkContact"] = .string(fit.blinks ? "fitted" : "source")
        }
        let origin = await originNote(asset, sha256: hash, state: state, command: "face.export", settings: .object(settings),
                                      rights: Rights(head?.licenses ?? []), data: [format: convention(format)], in: project)
        let result: JSONValue = .object(["file": .string("\(folder)/\(name)"), "origin": origin])
        let warnings = stateWarnings(asset, state)
        if context.dryRun { return CommandOutput(result, warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: name), stagedNote = staging.appending(path: note)
        try write(file.project, asset, format: format, head: head, fit: fit, to: staged)
        try origin.data(pretty: true).write(to: stagedNote)
        var items = [(staged, name), (stagedNote, note)]
        if head?.needsCredit == true {
            let stagedCredit = staging.appending(path: credit)
            try FileManager.default.copyItem(at: FaceHead.notice(), to: stagedCredit)
            items.append((stagedCredit, credit))
        }
        let outputs = try await project.publishExport(items, profile: profile)
        return CommandOutput(result, outputs: outputs, warnings: warnings)
    }

    private static func chosenHead(_ input: JSONValue, format: String) throws -> FaceHead? {
        let name = input["head"]?.stringValue, rig = input["rig"]?.stringValue
        if name != nil || rig != nil, format != "glb", format != "gltf" {
            throw CommandError("usage.notUsed", "A \(format) file holds no head.", next: "Pass --format glb, or leave head and rig out.")
        }
        if name != nil, rig != nil { throw CommandError("usage.notUsed", "Pass head or rig, not both.", next: "Leave one out.") }
        return try rig.map { try FaceHead(URL(filePath: $0)) } ?? FaceHead.named(name ?? "mask")
    }

    // MARK: Helpers

    private static func invalid(_ error: any Error) -> CommandError {
        (error as? CommandError).flatMap { $0.code == "face.unreadable" ? nil : $0 }
            ?? CommandError("face.invalid", "That would break the face project: \(error.localizedDescription)", next: "Run face.inspect to see the current values.")
    }

    private static func readBack(_ asset: Asset, in project: any ProjectAccess) throws -> OutputFile {
        let url = project.url(of: asset)
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        return OutputFile(path: asset.path, size: size, sha256: try FileHash.sha256(of: url))
    }

}
