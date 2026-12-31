import Foundation
import GTCore
import NeuralMotionStudioKit

extension MotionModule {
    private static let motionField = Field("motion", .asset, "The motion project", required: true, position: 0)

    // MARK: Create

    static let create = Command(
        name: "motion.create", summary: "Make a motion project from animation clips, or copy in an existing .nmotionproject file",
        input: Schema([Field("name", .string, "Name of the new asset", required: true, position: 0),
                       Field("clips", .inputPath, "A .bvh, .glb or .gltf file, or a folder of them; the tool's generated motion if left out", position: 1),
                       Field("from", .inputPath, "A .nmotionproject file to copy, with its history"),
                       Field("bvhScale", .number, "Meters for one unit in a BVH file; 0.01 if left out", range: 0.001...1),
                       Field("bvhRoot", .choice(["channel", "add"]), "How to read a BVH root with an offset and a position; channel if left out"),
                       Field("rig", .inputPath, "A rig .json, .glb or .gltf file to move the motion onto")]
                      + Rights.fields("clips")),
        output: Schema([Field("asset", .string, "Its id"), Field("facts", .object, "What is in it")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let name = try plainName(input["name"]?.stringValue ?? "", "name")
        guard !FileManager.default.fileExists(atPath: project.root.appending(path: "Assets/\(name).\(Studio.projectExtension)").path) else {
            throw CommandError("asset.exists", "There is already a motion project named \"\(name)\".", next: "Choose another name.")
        }
        let clips = input["clips"]?.stringValue.map { URL(filePath: $0) }, from = input["from"]?.stringValue.map { URL(filePath: $0) }
        if clips != nil, from != nil { throw CommandError("usage.notUsed", "Pass clips or from, not both.", next: "Leave one out.") }
        var settings: [String: JSONValue] = [:], warnings: [String] = [], data: Data
        var next: Project, file: MotionFile
        if let from {
            guard from.pathExtension.lowercased() == Studio.projectExtension else {
                throw CommandError("usage.wrongFile", "\(from.lastPathComponent) is not a .\(Studio.projectExtension) file.", next: "Pass --clips for animation files.")
            }
            file = try MotionFile(from)
            data = try Data(contentsOf: from)
            next = file.project
            settings["from"] = .string(from.lastPathComponent)
            warnings += linkedFileWarnings(file.history.references.map(\.path))
        } else {
            if let clips {
                let files = try clipFiles(clips)
                (next, warnings) = try importing(files, scale: input["bvhScale"]?.doubleValue, root: input["bvhRoot"]?.stringValue)
                settings["clips"] = .array(files.map { .string($0.lastPathComponent) })
            } else { next = Project() }
            next.name = name
            data = try HistoryTimeline(data: next.encoded(), tool: Studio.cli).encoded()
            file = try MotionFile(data: data)
        }
        for key in ["bvhScale", "bvhRoot"] {
            guard let value = input[key], value != .null else { continue }
            guard clips != nil else { throw CommandError("usage.notUsed", "\(key) only belongs to --clips.", next: "Leave it out.") }
            settings[key] = value
        }
        if let path = input["rig"]?.stringValue {
            let rig = URL(filePath: path)
            do {
                try next.setTarget(Data(contentsOf: rig), filename: rig.lastPathComponent)
                _ = try Engine.stage(next.withoutHistory, page: 0, mode: 0, time: 0, session: MotionCache())
            } catch {
                throw CommandError("usage.badRig", "\(rig.lastPathComponent) cannot be used: \(error.localizedDescription)", next: "Give a rig that fits the clips.")
            }
            settings["rig"] = .string(rig.lastPathComponent)
        }
        // Read the exact bytes that will be stored.
        do {
            if next != file.project { data = try file.changed(to: next, step: "Apply Rig") }
            file = try MotionFile(data: data)
        } catch { throw invalid(error) }
        if context.dryRun { return CommandOutput(.object(["facts": facts(file)]), warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: "\(name).\(Studio.projectExtension)")
        try data.write(to: staged, options: .withoutOverwriting)
        let asset = try await project.add(staged: staged, name: name, kind: kindID, tool: toolID,
                                          origin: Origin(command: "motion.create", settings: .object(settings.merging(Rights.kept(from: input)) { $1 })), caller: context.caller)
        return CommandOutput(.object(["asset": .string(asset.id), "facts": facts(try MotionFile(project.url(of: asset)))]),
                             outputs: [try readBack(asset, in: project)], warnings: warnings)
    }

    /// One file, or the clips directly inside a folder, by name. Links are left out: they could lead anywhere.
    private static func clipFiles(_ url: URL) throws -> [URL] {
        func isClip(_ file: URL) -> Bool { Engine.inputExtensions.contains(file.pathExtension.lowercased()) }
        let info = try url.resourceValues(forKeys: [.isDirectoryKey])
        guard info.isDirectory == true else {
            guard isClip(url) else { throw CommandError("usage.wrongFile", "\(url.lastPathComponent) is not an animation file.", next: "Give a .bvh, .glb or .gltf file.") }
            return [url]
        }
        let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)
            .filter { isClip($0) && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard (1...64).contains(files.count) else {
            throw CommandError("usage.wrongFile", "\(url.lastPathComponent) holds \(files.count) animation files.", next: "Give a folder with 1 to 64 .bvh, .glb or .gltf files.")
        }
        return files
    }

    /// The tool's own `import` command, in a temporary folder. What it says beyond the frame count comes back as warnings.
    private static func importing(_ files: [URL], scale: Double?, root: String?) throws -> (Project, [String]) {
        let isBVH = files.contains { $0.pathExtension.lowercased() == "bvh" }
        if !isBVH, scale != nil || root != nil { throw CommandError("usage.notUsed", "bvhScale and bvhRoot only belong to BVH files.", next: "Leave them out.") }
        let folder = FileManager.default.temporaryDirectory.appending(path: "gametools-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appending(path: "Import.\(Studio.projectExtension)")
        var arguments = ["import"] + files.map(\.path)
        // The tool only accepts this order.
        if let root { arguments += ["--bvh-root", root] }
        if let scale { arguments += ["--bvh-scale", String(scale)] }
        do {
            let report = try Engine.run(arguments + ["--out", output.path])
            return (try Project.read(Data(contentsOf: output)), report.split(separator: "\n").dropFirst().map(String.init))
        } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("usage.badClips", "The clips cannot be used: \(error.localizedDescription)", next: "All clips need the same skeleton. Look at the file named above.")
        }
    }

    // MARK: Inspect and check

    static let inspect = Command(
        name: "motion.inspect", summary: "Show the clips, controls, tags and history of a motion project, or the results of a training run",
        input: Schema([Field("motion", .asset, "The motion project or run", required: true, position: 0)]),
        output: Schema([Field("facts", .object, "What is in it"), Field("state", .string, "Whether the file is current")]), effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["motion"]?.stringValue, kinds: [kindID], or: [runKind])
        let facts = asset.kind == runKind ? try MotionRun(url).facts : facts(try MotionFile(url))
        return CommandOutput(.object(["asset": .string(asset.id), "facts": facts, "state": .string(state.rawValue)]), warnings: stateWarnings(asset, state))
    }

    static let check = Command(
        name: "motion.check", summary: "Check that a motion project opens, keeps a sound history and gives a working controller",
        input: Schema([motionField, Field("quality", .bool, "Also look for jumps, sliding feet and other faults in each clip", default: false)]),
        output: Schema([Field("frames", .int, "Frames at 60 Hz"), Field("joints", .int, "Joints in the skeleton"),
                        Field("clips", .list, "Name and frames of each clip"), Field("contacts", .object, "Planted frames of each foot"),
                        Field("cleanup", .object, "What foot cleaning did"), Field("retarget", .object, "How the motion fits the rig"),
                        Field("quality", .object, "The tool's clip report")]),
        effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["motion"]?.stringValue, kinds: [kindID])
        let file = try MotionFile(url)
        var result: [String: JSONValue] = [:], failed: CommandError?
        do {
            try file.history.verifyPayloads { _ = try Project.read($0) }
            let motion = file.project.withoutHistory, session = MotionCache()
            let source = try Engine.stage(motion, page: 1, mode: 0, time: 0, session: session)
            // Mode 0 is the classical controller. The others would train.
            _ = try Engine.stage(motion, page: 2, mode: 0, time: 0.25, session: session)
            result = [
                "frames": .int(source.count), "joints": .int(source.joints.count),
                "clips": .array(source.clips.map { .object(["name": .string($0.name), "frames": .int($0.count), "first": .int($0.first), "sourceFrames": .int($0.sourceFrames)]) }),
                "contacts": .object(Dictionary(uniqueKeysWithValues: zip(["left", "right"], source.curves).map { ($0, .int($1.count { $0 > 0.5 })) })),
            ]
            if let cleanup = source.cleanup { result["cleanup"] = try JSONValue(encoding: cleanup) }
            if let retarget = source.retarget { result["retarget"] = try JSONValue(encoding: retarget) }
            if input["quality"]?.boolValue == true {
                let report = try quality(motion)
                result["quality"] = try JSONValue(encoding: report)
                // As the tool's own check, which ends with 1 then.
                if !report.passed { failed = CommandError("motion.findings", "\(report.flagged) of \(report.rows.count) clips have findings. See quality.") }
            }
        } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("motion.checkFailed", "\"\(asset.name)\": \(error.localizedDescription)", next: "Run motion.inspect, then fix it with motion.set.")
        }
        return CommandOutput(.object(result), warnings: stateWarnings(asset, state) + file.history.warnings, failed: failed)
    }

    /// The tool's `check` command reads a folder of clips, so give it this project's, as they are after trimming and cleaning.
    private static func quality(_ motion: Project) throws -> ClipCheck.Report {
        let folder = FileManager.default.temporaryDirectory.appending(path: "gametools-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try ClipExport.write(motion, format: .glb, to: folder)
        return try ClipCheck.run(folder)
    }

    // MARK: Set

    static let set = Command(
        name: "motion.set", summary: "Change one control, switch or clip range of a motion project",
        input: Schema([motionField,
                       Field("setting", .string, "Such as speed, footPosition, cleanFeet, up, tag or clip.1.trim", required: true, position: 1),
                       Field("value", .string, "The new value", required: true, position: 2)]),
        output: Schema([Field("before", .string, "The old value"), Field("changed", .bool, "False when it already had this value")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["motion"]?.stringValue, kinds: [kindID])
        guard state != .changedOutside else {
            throw CommandError("asset.changedOutside", "Another program changed \(asset.name).", next: "Accept the change first. Nothing was overwritten.")
        }
        let setting = input["setting"]?.stringValue ?? "", value = input["value"]?.stringValue ?? ""
        let file = try MotionFile(url)
        var next = file.project
        let before = try MotionSettings.apply(setting, value, to: &next, clips: file.clips)
        let changed = next != file.project
        let result: JSONValue = .object(["asset": .string(asset.id), "setting": .string(setting), "value": .string(value), "before": before, "changed": .bool(changed)])
        let data: Data
        do { data = try file.changed(to: next, step: "Set \(setting)"); _ = try MotionFile(data: data) } catch { throw invalid(error) }
        let warnings = stateWarnings(asset, state)
        guard changed, !context.dryRun else { return CommandOutput(result, warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: url.lastPathComponent)
        try data.write(to: staged, options: .withoutOverwriting)
        let origin = Origin(command: "motion.set", settings: .object(Rights.kept(from: asset.origin?.settings).merging(["setting": .string(setting), "value": .string(value)]) { $1 }),
                            sources: asset.origin?.sources ?? [])
        let saved = try await project.replace(asset.id, staged: staged, origin: origin, caller: context.caller)
        return CommandOutput(result, outputs: [try readBack(saved, in: project)], warnings: warnings)
    }

    // MARK: Preview

    static let preview = Command(
        name: "motion.preview", summary: "Make a small picture of one frame of a motion project",
        input: Schema([motionField, Field("view", .choice(views), "clip is the source motion; match is what the controller picks", default: "clip"),
                       Field("time", .number, "Where in the motion, from 0 to 1", default: 0.25, range: 0...1),
                       Field("maxPixel", .int, "Longest side in pixels", default: 512, range: 16...1024)]),
        output: Schema([Field("view", .string, "What the picture shows")]), effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["motion"]?.stringValue, kinds: [kindID])
        let view = input["view"]?.stringValue ?? "clip"
        let png = try picture(try MotionFile(url).project, view: view, time: input["time"]?.doubleValue ?? 0.25, maxPixel: input["maxPixel"]?.intValue ?? 512)
        let outputs = context.dryRun ? [] : [try savePreview(png, label: "\(asset.id)-\(view)", project)]
        return CommandOutput(.object(["view": .string(view)]), outputs: outputs, warnings: stateWarnings(asset, state))
    }

    // MARK: Export

    static let export = Command(
        name: "motion.export", summary: "Write files a game or Blender can load from a motion project or a training run",
        input: Schema([Field("motion", .asset, "The motion project or run", required: true, position: 0),
                       Field("format", .choice(motionFormats + runFormats.filter { !motionFormats.contains($0) }),
                             "nmotion is the controller; glb and bvh are animation clips; networks and metrics need a run", default: "nmotion"),
                       Field("profile", .string, "Folder inside Exports", default: "motion"),
                       Field("name", .string, "Name of the file or folder; the asset's name if left out")]),
        output: Schema([Field("file", .string, "Where it is"), Field("origin", .object, "Tool, sources and licenses")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let format = input["format"]?.stringValue ?? "nmotion", all = [(kindID, motionFormats), (runKind, runFormats)]
        // A run often has the name of its project. Then a format that only runs have means the run.
        let first = all.first { $0.1.contains(format) }?.0 ?? kindID
        let (asset, url, state) = try await project.asset(input["motion"]?.stringValue, kinds: [first], or: all.map(\.0))
        guard (asset.kind == runKind ? runFormats : motionFormats).contains(format) else {
            throw CommandError("usage.notUsed", "A \(asset.kind) has no \(format) export.",
                               next: asset.kind == runKind ? "Pass the motion project instead." : "Run motion.train, then export the run.")
        }
        let profile = try plainName(input["profile"]?.stringValue ?? "motion", "profile")
        let stem = try plainName(input["name"]?.stringValue ?? asset.name, "name"), ending = endings[format]!
        let name = stem.lowercased().hasSuffix(ending.lowercased()) ? stem : stem + ending
        let note = "\(name).origin.json", folder = "Exports/\(profile)"
        for file in [name, note] where FileManager.default.fileExists(atPath: project.root.appending(path: "\(folder)/\(file)").path) {
            throw CommandError("export.exists", "\(folder)/\(file) already exists. Nothing is ever replaced.", next: "Pass --name with another name.")
        }
        // Hash and export the same content.
        let hash = try FileHash.sha256(of: url)
        let run = asset.kind == runKind ? try MotionRun(url) : nil, file = run == nil ? try MotionFile(url) : nil
        if format == "nmotion", let file, needsTraining(file.project) {
            throw CommandError("motion.needsTraining", "\"\(asset.name)\" is set to export learned weights, which only motion.train makes.",
                               next: "Run motion.train and export the run, or set learned to 0.")
        }
        let rights = format == "runtime" ? runtimeRights
            : run.map { Rights($0.manifest.licenses, commercialUse: $0.manifest.commercialUse) } ?? file?.rights(asset.origin?.settings) ?? Rights()
        let origin = await originNote(asset, sha256: hash, state: state, command: "motion.export", settings: .object(["format": .string(format)]),
                                      rights: rights, data: [format: convention(format)], in: project)
        let result: JSONValue = .object(["file": .string("\(folder)/\(name)"), "origin": origin])
        let warnings = stateWarnings(asset, state)
        if context.dryRun { return CommandOutput(result, warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: name), stagedNote = staging.appending(path: note)
        if let run { try write(run, format: format, to: staged) } else if let file { try write(file.project, asset, format: format, to: staged) }
        try origin.data(pretty: true).write(to: stagedNote)
        let outputs = try await project.publishExport([(staged, name), (stagedNote, note)], profile: profile)
        return CommandOutput(result, outputs: outputs, warnings: warnings)
    }

    // MARK: Helpers

    private static func invalid(_ error: any Error) -> CommandError {
        (error as? CommandError).flatMap { $0.code == "motion.unreadable" ? nil : $0 }
            ?? CommandError("motion.invalid", "That would break the motion project: \(error.localizedDescription)", next: "Run motion.inspect to see the current values.")
    }

    private static func readBack(_ asset: Asset, in project: any ProjectAccess) throws -> OutputFile {
        let url = project.url(of: asset)
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        return OutputFile(path: asset.path, size: size, sha256: try FileHash.sha256(of: url))
    }

}
