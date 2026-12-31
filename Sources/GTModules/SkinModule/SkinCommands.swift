import Foundation
import GTCore
import StudioKit

extension SkinModule {
    private static let skinField = Field("skin", .asset, "The skin project", required: true, position: 0)

    // MARK: Create

    static let create = Command(
        name: "skin.create", summary: "Make a skin project for one joint that bends around one axis, or copy in an existing .nskinproject file",
        input: Schema([Field("name", .string, "Name of the new asset", required: true, position: 0),
                       Field("from", .inputPath, "A .nskinproject file to copy, with its history"),
                       Field("mesh", .inputPath, "A rigged .glb or .gltf character; the sample arm if left out"),
                       Field("contacts", .inputPath, "A .json file with contact shapes, for the solver only"),
                       Field("joint", .int, "Which joint of the character bends, counted from 0. Only this one is corrected", range: 0...Double(Engine.maximumJointIndex)),
                       Field("axis", .choice(SkinSettings.axes), "The one axis it bends around")]
                      + Rights.fields("character")),
        output: Schema([Field("asset", .string, "Its id"), Field("facts", .object, "What is in it")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let name = try plainName(input["name"]?.stringValue ?? "", "name")
        guard !FileManager.default.fileExists(atPath: project.root.appending(path: "Assets/\(name).\(Studio.projectExtension)").path) else {
            throw CommandError("asset.exists", "There is already a skin project named \"\(name)\".", next: "Choose another name.")
        }
        var settings: [String: JSONValue] = [:], warnings: [String] = []
        var data: Data
        let file: SkinFile
        if let path = input["from"]?.stringValue {
            let url = URL(filePath: path)
            guard url.pathExtension.lowercased() == Studio.projectExtension else {
                throw CommandError("usage.wrongFile", "\(url.lastPathComponent) is not a .\(Studio.projectExtension) file.", next: "Pass --mesh for a character.")
            }
            file = try SkinFile(url)
            data = try Data(contentsOf: url)
            warnings = linkedFileWarnings(file.history.references.map(\.path))
            settings["from"] = .string(url.lastPathComponent)
        } else {
            var new = Project()
            new.name = name
            file = try SkinFile(new: new)
            data = try file.history.encoded()
        }
        var next = file.project
        if let path = input["mesh"]?.stringValue {
            let url = URL(filePath: path)
            guard Engine.inputExtensions.contains(url.pathExtension.lowercased()) else {
                throw CommandError("usage.wrongFile", "\(url.lastPathComponent) is not a glTF file.", next: "Give a .glb or .gltf file.")
            }
            do { next = try Engine.importCharacter(Data(contentsOf: url), from: url, replacing: next).project } catch {
                throw CommandError("usage.badMesh", "\(url.lastPathComponent) cannot be used: \(error.localizedDescription)", next: "Give one rigged mesh in a single file.")
            }
            next.name = name
            settings["mesh"] = .string(url.lastPathComponent)
        }
        for (key, value) in [("joint", input["joint"]?.intValue.map(String.init)), ("axis", input["axis"]?.stringValue)] {
            guard let value else { continue }
            _ = try SkinSettings.apply(key, value, to: &next)
            settings[key] = .string(value)
        }
        if let path = input["contacts"]?.stringValue {
            let url = URL(filePath: path)
            do { try next.importColliders(Data(contentsOf: url)) } catch {
                throw CommandError("usage.badContacts", "\(url.lastPathComponent) cannot be used: \(error.localizedDescription)", next: "Give a list of spheres, capsules, boxes or grids.")
            }
            settings["contacts"] = .string(url.lastPathComponent)
        }
        // Read the exact bytes that will be stored.
        let result: SkinFile
        do {
            if next != file.project { data = try file.changed(to: next, step: "Import") }
            result = try SkinFile(data: data)
        } catch { throw invalid(error) }
        if context.dryRun { return CommandOutput(.object(["facts": facts(result)]), warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: "\(name).\(Studio.projectExtension)")
        try data.write(to: staged, options: .withoutOverwriting)
        let asset = try await project.add(staged: staged, name: name, kind: kindID, tool: toolID,
                                          origin: Origin(command: "skin.create", settings: .object(settings.merging(Rights.kept(from: input)) { $1 })), caller: context.caller)
        return CommandOutput(.object(["asset": .string(asset.id), "facts": facts(try SkinFile(project.url(of: asset)))]),
                             outputs: [try readBack(asset, in: project)], warnings: warnings)
    }

    // MARK: Inspect and check

    static let inspect = Command(
        name: "skin.inspect", summary: "Show the joint, the settings and the runs of a skin project, or the results of a training",
        input: Schema([Field("skin", .asset, "The skin project or training", required: true, position: 0)]),
        output: Schema([Field("facts", .object, "What is in it"), Field("state", .string, "Whether the file is current")]), effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["skin"]?.stringValue, kinds: [kindID], or: [trainingKind])
        let facts = asset.kind == kindID ? facts(try SkinFile(url)) : facts(try openTraining(url))
        return CommandOutput(.object(["asset": .string(asset.id), "facts": facts, "state": .string(state.rawValue)]), warnings: stateWarnings(asset, state))
    }

    static let check = Command(
        name: "skin.check", summary: "Check that a skin project opens, keeps a sound history and can be solved at its bend. Nothing is trained",
        input: Schema([skinField]),
        output: Schema([Field("metrics", .object, "What the tool measured, such as the volume and the energy"), Field("triangles", .int, "Triangles in the preview")]),
        effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["skin"]?.stringValue, kinds: [kindID])
        let file = try SkinFile(url)
        var metrics: [(String, String)], triangles: Int
        do {
            try file.history.verifyPayloads { _ = try Project.read($0) }
            // Modes 4 and 5 would train, so they are never used here. Time 0 is the largest bend.
            let view = try Engine.preview(file.project, mode: 0, time: 0)
            (metrics, triangles) = (view.metrics, view.mesh.vertices.count / 3)
            if file.project.importedColliderCount > 0 || file.project["probe"] > 0.5 {
                metrics += try Engine.stage(file.project, page: 2, mode: 0, time: 0).metrics
            }
        } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("skin.checkFailed", "\"\(asset.name)\": \(error.localizedDescription)", next: "Run skin.inspect, then fix it with skin.set.")
        }
        return CommandOutput(.object([
            "metrics": .object(Dictionary(metrics.map { ($0.0, .string($0.1)) }) { a, _ in a }), "triangles": .int(triangles),
        ]), warnings: stateWarnings(asset, state) + file.history.warnings)
    }

    // MARK: Set

    static let set = Command(
        name: "skin.set", summary: "Change one setting of a skin project",
        input: Schema([skinField,
                       Field("setting", .string, "Such as bend, stiffness, cell, joint, axis or guardedTraining", required: true, position: 1),
                       Field("value", .string, "The new value", required: true, position: 2)]),
        output: Schema([Field("before", .string, "The old value"), Field("changed", .bool, "False when it already had this value")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["skin"]?.stringValue, kinds: [kindID])
        guard state != .changedOutside else {
            throw CommandError("asset.changedOutside", "Another program changed \(asset.name).", next: "Accept the change first. Nothing was overwritten.")
        }
        let setting = input["setting"]?.stringValue ?? "", value = input["value"]?.stringValue ?? ""
        let file = try SkinFile(url)
        var next = file.project
        let before = try SkinSettings.apply(setting, value, to: &next)
        let changed = next != file.project
        let result: JSONValue = .object(["asset": .string(asset.id), "setting": .string(setting), "value": .string(value), "before": before, "changed": .bool(changed)])
        let data: Data
        do { data = try file.changed(to: next, step: "Set \(setting)"); _ = try SkinFile(data: data) } catch { throw invalid(error) }
        let warnings = stateWarnings(asset, state)
        guard changed, !context.dryRun else { return CommandOutput(result, warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: url.lastPathComponent)
        try data.write(to: staged, options: .withoutOverwriting)
        let origin = Origin(command: "skin.set", settings: .object(Rights.kept(from: asset.origin?.settings).merging(["setting": .string(setting), "value": .string(value)]) { $1 }),
                            sources: asset.origin?.sources ?? [])
        let saved = try await project.replace(asset.id, staged: staged, origin: origin, caller: context.caller)
        return CommandOutput(result, outputs: [try readBack(saved, in: project)], warnings: warnings)
    }

    // MARK: Preview

    static let preview = Command(
        name: "skin.preview", summary: "Make a small picture of a skin project, or of a training's learned skin. Nothing is trained",
        input: Schema([Field("skin", .asset, "The skin project or training", required: true, position: 0),
                       Field("view", .choice(views), "What to show of a project: two plain blends, or the solver's result. A training always shows the learned skin"),
                       Field("bend", .number, "Bend in degrees; the project's own if left out", range: 0...135),
                       Field("maxPixel", .int, "Longest side in pixels", default: 384, range: 16...1024)]),
        output: Schema([Field("view", .string, "What it shows")]), effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["skin"]?.stringValue, kinds: [kindID], or: [trainingKind])
        let side = input["maxPixel"]?.intValue ?? 384
        let view: String, png: Data
        if asset.kind == trainingKind {
            if let extra = ["view", "bend"].first(where: { input[$0].map { $0 != .null } ?? false }) {
                throw CommandError("usage.notUsed", "\(extra) is not used for a training.", next: "Leave it out, or choose a skin project.")
            }
            view = "learned"
            png = try picture(openTraining(url), maxPixel: side)
        } else {
            view = input["view"]?.stringValue ?? "solve"
            var skin = try SkinFile(url).project
            if let bend = input["bend"]?.doubleValue {
                skin["bend"] = bend
                // The joint limits would otherwise hold it back.
                skin["minAngle"] = 0
                skin["maxAngle"] = 135
            }
            png = try picture(skin, view: view, maxPixel: side)
        }
        let outputs = context.dryRun ? [] : [try savePreview(png, label: "\(asset.id)-\(view)", project)]
        return CommandOutput(.object(["view": .string(view)]), outputs: outputs, warnings: stateWarnings(asset, state))
    }

    // MARK: Export

    static let export = Command(
        name: "skin.export", summary: "Write files a game can load from a finished training, or the solver's pose of a skin project as OBJ",
        input: Schema([Field("skin", .asset, "The training, or the skin project for obj", required: true, position: 0),
                       Field("format", .choice(["obj"] + trainedFormats), "nskinmodel for a training and obj for a skin project if left out"),
                       Field("profile", .string, "Folder inside Exports", default: "skin"),
                       Field("name", .string, "Name of the file; the asset's name if left out")]),
        output: Schema([Field("file", .string, "Where it is"), Field("origin", .object, "Tool, sources and licenses")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        // A training often has the name of its project. Then the format says which one is meant.
        let given = input["format"]?.stringValue
        let (asset, url, state) = try await project.asset(input["skin"]?.stringValue, kinds: [(given ?? "obj") == "obj" ? kindID : trainingKind], or: [kindID, trainingKind])
        let format = given ?? (asset.kind == kindID ? "obj" : "nskinmodel")
        guard asset.kind == trainingKind || format == "obj" else {
            throw CommandError("usage.needsTraining", "\(format) needs a finished training.", next: "Run skin.train on \"\(asset.name)\", then export its result.")
        }
        guard asset.kind == kindID || format != "obj" else {
            throw CommandError("usage.wrongKind", "obj is the solver's pose of a skin project, not of a training.", next: "Choose the skin project, or another --format.")
        }
        // Hash and export the same bytes.
        let hash = try FileHash.sha256(of: url)
        let training = asset.kind == trainingKind ? try openTraining(url) : nil
        if training == nil { _ = try SkinFile(url) }
        let made = training?.file(format)
        if training != nil, made == nil {
            throw CommandError("skin.notTrained", "\"\(asset.name)\" was trained without \(format).", next: "Run \(trainAgain(format)).")
        }
        let profile = try plainName(input["profile"]?.stringValue ?? "skin", "profile")
        let stem = try plainName(input["name"]?.stringValue ?? asset.name, "name")
        let ending = SkinTraining.exports[format]?.ending ?? ".obj"
        let name = stem.lowercased().hasSuffix(ending.lowercased()) ? stem : stem + ending
        let note = "\(name).origin.json", folder = "Exports/\(profile)"
        for file in [name, note] where FileManager.default.fileExists(atPath: project.root.appending(path: "\(folder)/\(file)").path) {
            throw CommandError("export.exists", "\(folder)/\(file) already exists. Nothing is ever replaced.", next: "Pass --name with another name.")
        }
        let origin = await originNote(asset, sha256: hash, state: state, command: "skin.export", settings: .object(["format": .string(format)]),
                                      rights: rights(asset), data: [format: convention(format)], in: project)
        let result: JSONValue = .object(["file": .string("\(folder)/\(name)"), "origin": origin])
        let warnings = stateWarnings(asset, state)
        if context.dryRun { return CommandOutput(result, warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: name), stagedNote = staging.appending(path: note)
        if let made { try FileManager.default.copyItem(at: made, to: staged) } else { try writePose(url, asset, to: staged) }
        guard try FileHash.sha256(of: url) == hash else {
            throw CommandError("asset.changedOutside", "\(asset.name) changed during the export.", next: "Export it again.")
        }
        try origin.data(pretty: true).write(to: stagedNote)
        let outputs = try await project.publishExport([(staged, name), (stagedNote, note)], profile: profile)
        return CommandOutput(result, outputs: outputs, warnings: warnings)
    }

    // MARK: Helpers

    private static func invalid(_ error: any Error) -> CommandError {
        (error as? CommandError).flatMap { $0.code == "skin.unreadable" ? nil : $0 }
            ?? CommandError("skin.invalid", "That would break the skin project: \(error.localizedDescription)", next: "Run skin.inspect to see the current values.")
    }

    private static func readBack(_ asset: Asset, in project: any ProjectAccess) throws -> OutputFile {
        let url = project.url(of: asset)
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        return OutputFile(path: asset.path, size: size, sha256: try FileHash.sha256(of: url))
    }

}
