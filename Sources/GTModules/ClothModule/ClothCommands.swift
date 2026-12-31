import Foundation
import GTCore
import NeuralClothKit

extension ClothModule {
    private static let clothField = Field("cloth", .asset, "The cloth project", required: true, position: 0)

    // MARK: Create

    static let create = Command(
        name: "cloth.create", summary: "Make a cloth project: the tool's demo sleeve, a glTF scene with a body and a garment, or a copy of a .nclothproject",
        input: Schema([Field("name", .string, "Name of the new asset", required: true, position: 0),
                       Field("from", .inputPath, "A .nclothproject folder to copy, with its trained model"),
                       Field("scene", .inputPath, "A .glb or .gltf scene with a skinned body, a garment and at least one animation"),
                       Field("body", .string, "The body's mesh in the scene; the tool's suggestion if left out"),
                       Field("garment", .string, "The garment's mesh in the scene; the tool's suggestion if left out"),
                       Field("clips", .list, "Names of the animations to use; all of them if left out"),
                       Field("framesPerSecond", .number, "Frames per second for the scene's animations; 30 if left out", range: 1...1000),
                       Field("model", .inputPath, "A .nclothmodel that was trained for this garment")]
                      + Rights.fields("scene")),
        output: Schema([Field("asset", .string, "Its id"), Field("facts", .object, "What is in it")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let name = try plainName(input["name"]?.stringValue ?? "", "name"), folderName = "\(name).\(ClothProjectFormat.fileExtension)"
        guard !FileManager.default.fileExists(atPath: project.root.appending(path: "Assets/\(folderName)").path) else {
            throw CommandError("asset.exists", "There is already a cloth project named \"\(name)\".", next: "Choose another name.")
        }
        let from = input["from"]?.stringValue.map { URL(filePath: $0) }, scene = input["scene"]?.stringValue.map { URL(filePath: $0) }
        guard from == nil || scene == nil else { throw CommandError("usage.notUsed", "--from and --scene cannot be used together.", next: "Leave one of them out.") }
        if scene == nil, let extra = ["body", "garment", "clips", "framesPerSecond"].first(where: { input[$0].map { $0 != .null } ?? false }) {
            throw CommandError("usage.notUsed", "\(extra) is only used with a scene.", next: "Pass --scene, or leave it out.")
        }
        var settings: [String: JSONValue] = [:], warnings: [String] = []
        var new: ClothProject
        if let from {
            guard from.pathExtension.lowercased() == ClothProjectFormat.fileExtension else {
                throw CommandError("usage.wrongFile", "\(from.lastPathComponent) is not a .\(ClothProjectFormat.fileExtension) folder.", next: "Pass --scene for a glTF scene.")
            }
            let file = try ClothFile(from)
            new = file.project
            warnings = file.warnings
            settings["from"] = .string(from.lastPathComponent)
        } else if let scene {
            (new, warnings) = try imported(scene, input)
            new.name = name
            settings["scene"] = .string(scene.lastPathComponent)
        } else {
            new = DemoProject.make()
            new.name = name
        }
        var model: Data?
        if let path = input["model"]?.stringValue {
            let url = URL(filePath: path)
            do {
                let data = try Data(contentsOf: url)
                try NeuralClothModel(data: data).checkCompatible(with: new)
                model = data
            } catch { throw CommandError("usage.badModel", "\(url.lastPathComponent) cannot be used: \(text(error))", next: "Choose the model that was trained for this garment.") }
            settings["model"] = .string(url.lastPathComponent)
        }
        do { try new.validate() } catch { throw CommandError("usage.badScene", "This cannot become a cloth project: \(text(error))") }
        // A dry run makes the same folder outside the project, so its facts are the real ones.
        let staging = context.dryRun ? FileManager.default.temporaryDirectory.appending(path: "gametools-cloth-\(UUID().uuidString)", directoryHint: .isDirectory)
            : try await project.stagingFolder()
        if context.dryRun { try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: folderName, directoryHint: .isDirectory)
        // A copied project keeps its exact files.
        if let from { try FileManager.default.copyItem(at: from, to: staged) } else { try new.save(to: staged) }
        if let model { try ClothFile.put(model, in: staged) }
        let made = facts(try ClothFile(staged))
        if context.dryRun { return CommandOutput(.object(["name": .string(name), "facts": made]), warnings: warnings) }
        let asset = try await project.add(staged: staged, name: name, kind: kindID, tool: toolID,
                                          origin: Origin(command: "cloth.create", settings: .object(settings.merging(Rights.kept(from: input)) { $1 })), caller: context.caller)
        return CommandOutput(.object(["asset": .string(asset.id), "facts": made]), outputs: [try readBack(asset, in: project)], warnings: warnings)
    }

    /// The tool's own import, with the choices of its import sheet.
    private static func imported(_ scene: URL, _ input: JSONValue) throws -> (ClothProject, [String]) {
        do {
            let summary = try GLTFImporter.inspect(scene), meshes = summary.objects.map(\.name).joined(separator: ", ")
            func mesh(_ field: String, _ suggested: Int?) throws -> Int {
                guard let wanted = input[field]?.stringValue else {
                    if let suggested { return suggested }
                    throw CommandError("usage.badScene", "\(scene.lastPathComponent) has no mesh that could be the \(field).", next: "Name one with --\(field). There is: \(meshes).")
                }
                if let found = summary.objects.first(where: { $0.name == wanted }) ?? summary.objects.first(where: { $0.name.lowercased() == wanted.lowercased() }) { return found.id }
                throw CommandError("usage.badChoice", "There is no mesh \"\(wanted)\" in \(scene.lastPathComponent).", next: "There is: \(meshes).")
            }
            var clips: [Int]?
            if let wanted = input["clips"]?.arrayValue {
                clips = try wanted.map { name in
                    guard let clip = summary.clips.first(where: { .string($0.name) == name }) else {
                        throw CommandError("usage.badChoice", "There is no animation \"\(name.stringValue ?? "")\" in \(scene.lastPathComponent).",
                                           next: "There is: \(summary.clips.map(\.name).joined(separator: ", ")).")
                    }
                    return clip.id
                }
            }
            let options = GLTFImportOptions(body: try mesh("body", summary.suggestedBody), garment: try mesh("garment", summary.suggestedGarment), clips: clips,
                                            framesPerSecond: Float(input["framesPerSecond"]?.doubleValue ?? 30))
            let result = try GLTFImporter.importProject(from: scene, options: options)
            return (result.project, result.notes)
        } catch let error as CommandError { throw error } catch {
            throw CommandError("usage.badScene", "\(scene.lastPathComponent) cannot be used: \(text(error))", next: "Give a scene with a skinned body, a garment and an animation.")
        }
    }

    // MARK: Inspect and check

    static let inspect = Command(
        name: "cloth.inspect", summary: "Show the meshes, motions, settings and trained model of a cloth project",
        input: Schema([clothField]), output: Schema([Field("facts", .object, "What is in it"), Field("state", .string, "Whether the folder is current")]), effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["cloth"]?.stringValue, kinds: [kindID])
        let file = try ClothFile(url)
        return CommandOutput(.object(["asset": .string(asset.id), "facts": facts(file), "state": .string(state.rawValue)]), warnings: stateWarnings(asset, state) + file.warnings)
    }

    static let check = Command(
        name: "cloth.check", summary: "Check that a cloth project can be trained. Everything runs on the CPU and nothing is trained",
        input: Schema([clothField, Field("measure", .bool, "Also compare the trained cloth with plain skinning over every frame, which can take minutes", default: false)]),
        output: Schema([Field("issues", .list, "What the tool found, with what to do about it"), Field("parameters", .int, "Numbers that training adjusts"),
                        Field("energy", .object, "Mean energy per frame without and with the trained model. Less is better")]),
        effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["cloth"]?.stringValue, kinds: [kindID])
        let file = try ClothFile(url), found = GarmentCheck.run(file.project)
        guard found.canTrain else { throw failed(found, asset) }
        var measured: JSONValue = .null
        if input["measure"]?.boolValue == true {
            guard let model = file.model else {
                throw CommandError("cloth.notTrained", "\"\(asset.name)\" has no trained model to measure.", next: "Run cloth.train on it, or leave out --measure.")
            }
            do { measured = energy(try ClothEvaluation.evaluate(project: file.project, model: model, shouldContinue: { !Task.isCancelled })) } catch {
                throw CommandError("cloth.cannotMeasure", "\"\(asset.name)\" cannot be measured: \(text(error))")
            }
            try Task.checkCancellation()
        }
        let issues = found.issues.map { issue -> JSONValue in
            .object(["id": .string(issue.id), "severity": .string(issue.severity.rawValue), "title": .string(issue.title), "detail": .string(issue.detail), "remedy": .string(issue.remedy)])
        }
        return CommandOutput(.object(["issues": .array(issues), "parameters": .int(found.dryRun?.trainableParameters ?? 0), "energy": measured]),
                             warnings: stateWarnings(asset, state) + file.warnings)
    }

    // MARK: Set

    static let set = Command(
        name: "cloth.set", summary: "Change one setting of a cloth project. A trained model that no longer fits is set aside, and undo brings it back",
        input: Schema([clothField,
                       Field("setting", .string, "Such as stretchStiffness, arealDensity, staticSteps, basisSize or validationSequences", required: true, position: 1),
                       Field("value", .string, "The new value; none clears an optional one", required: true, position: 2)]),
        output: Schema([Field("before", .string, "The old value"), Field("changed", .bool, "False when it already had this value"),
                        Field("trained", .bool, "Whether it still has a trained model that fits")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["cloth"]?.stringValue, kinds: [kindID])
        guard state != .changedOutside else {
            throw CommandError("asset.changedOutside", "Another program changed \"\(asset.name)\".", next: "Accept the change first. Nothing was overwritten.")
        }
        let setting = input["setting"]?.stringValue ?? "", value = input["value"]?.stringValue ?? ""
        let file = try ClothFile(url)
        var next = file.project
        let before = try ClothSettings.apply(setting, value, to: &next)
        let changed = next != file.project, keepsModel = !changed || setting == "name"
        var warnings = stateWarnings(asset, state) + file.warnings
        if file.model != nil, !keepsModel { warnings.append("The trained model no longer fits, so it is kept in the project under another name. Undo brings it back.") }
        let result: JSONValue = .object(["asset": .string(asset.id), "setting": .string(setting), "value": .string(value), "before": before, "changed": .bool(changed),
                                         "trained": .bool(file.model != nil && keepsModel)])
        guard changed, !context.dryRun else { return CommandOutput(result, warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: url.lastPathComponent, directoryHint: .isDirectory)
        do {
            try file.write(next, to: staged, keepsModel: keepsModel)
            guard try ClothFile(staged).project == next else { throw ClothProjectError.io("the saved project reads back differently") }
        } catch let error as CommandError { throw error } catch { throw CommandError("cloth.cannotSave", "\"\(asset.name)\" could not be saved: \(text(error))", next: "Nothing was changed.") }
        let origin = Origin(command: "cloth.set", settings: .object(Rights.kept(from: asset.origin?.settings).merging(["setting": .string(setting), "value": .string(value)]) { $1 }),
                            sources: asset.origin?.sources ?? [])
        let saved = try await project.replace(asset.id, staged: staged, origin: origin, caller: context.caller)
        return CommandOutput(result, outputs: [try readBack(saved, in: project)], warnings: warnings)
    }

    // MARK: Preview

    static let preview = Command(
        name: "cloth.preview", summary: "Make a small picture of the body and the cloth at one frame. Nothing is trained",
        input: Schema([clothField,
                       Field("view", .choice(views), "The trained cloth, or plain skinning; trained when there is a model"),
                       Field("motion", .string, "Name of the motion; the first one if left out"),
                       Field("frame", .int, "Which frame, counted from 0; a quarter into the motion if left out", range: 0...1e7),
                       Field("maxPixel", .int, "Longest side in pixels", default: 384, range: 16...1024)]),
        output: Schema([Field("view", .string, "What it shows")]), effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["cloth"]?.stringValue, kinds: [kindID])
        let file = try ClothFile(url), view = input["view"]?.stringValue ?? (file.model == nil ? "skinned" : "trained")
        guard view == "skinned" || file.model != nil else {
            throw CommandError("cloth.notTrained", "\"\(asset.name)\" has no trained model to show.", next: "Run cloth.train on it, or use --view skinned.")
        }
        let motion = try motion(input["motion"]?.stringValue, in: file.project), frames = file.project.sequences[motion].frameCount
        let frame = input["frame"]?.intValue
        if let frame, frame >= frames { throw CommandError("usage.outOfRange", "This motion has \(frames) frames.", next: "Use 0 to \(frames - 1).") }
        let png = try picture(file, view: view, motion: motion, frame: frame, maxPixel: input["maxPixel"]?.intValue ?? 384)
        let outputs = context.dryRun ? [] : [try savePreview(png, label: "\(asset.id)-\(view)", project)]
        return CommandOutput(.object(["view": .string(view)]), outputs: outputs, warnings: stateWarnings(asset, state) + file.warnings)
    }

    // MARK: Export

    static let export = Command(
        name: "cloth.export", summary: "Write files a game can load: the trained model, an animated scene, a point cache or the runtime's source code",
        input: Schema([clothField,
                       Field("format", .choice(formats), "What to write. Only nclothmodel and runtime need a trained model", default: "glb"),
                       Field("body", .bool, "Put the body into a glb, usda or usdz as well; true if left out"),
                       Field("motion", .string, "Name of the motion for a pc2; the first one if left out"),
                       Field("pushOut", .bool, "Push the cloth of a pc2 out of the body; false if left out"),
                       Field("metal", .bool, "Add the Metal runtime to the source code; false if left out"),
                       Field("profile", .string, "Folder inside Exports", default: "cloth"),
                       Field("name", .string, "Name of the file; the asset's name if left out")]),
        output: Schema([Field("files", .list, "Where they are"), Field("origin", .object, "Tool, sources and licenses")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["cloth"]?.stringValue, kinds: [kindID])
        let format = input["format"]?.stringValue ?? "glb"
        for (field, uses) in [("body", ["glb", "usda", "usdz"]), ("motion", ["pc2"]), ("pushOut", ["pc2"]), ("metal", ["runtime"])]
        where !uses.contains(format) && input[field].map({ $0 != .null }) ?? false {
            throw CommandError("usage.notUsed", "\(field) is not used for \(format).", next: "Leave it out, or choose \(uses.joined(separator: " or ")).")
        }
        // Hash and export the same bytes.
        let hash = try FileHash.sha256(of: url), file = try ClothFile(url)
        guard file.model != nil || !needsModel.contains(format) else {
            throw CommandError("cloth.notTrained", "\(format) needs a trained model, and \"\(asset.name)\" has none.", next: "Run cloth.train on it, then export the result.")
        }
        let options = ExportOptions(body: input["body"]?.boolValue ?? true, motion: try motion(input["motion"]?.stringValue, in: file.project),
                                    pushOut: input["pushOut"]?.boolValue ?? false, metal: input["metal"]?.boolValue ?? false)
        let profile = try plainName(input["profile"]?.stringValue ?? "cloth", "profile")
        var stem = try plainName(input["name"]?.stringValue ?? asset.name, "name")
        if stem.lowercased().hasSuffix(".\(format)"), stem.count > format.count + 1 { stem.removeLast(format.count + 1) }
        // A pc2 comes with the mesh it belongs to. Each file says by itself where it came from.
        let names = files(format, name: stem), notes = names.map { "\($0).origin.json" }, folder = "Exports/\(profile)"
        for name in names + notes where FileManager.default.fileExists(atPath: project.root.appending(path: "\(folder)/\(name)").path) {
            throw CommandError("export.exists", "\(folder)/\(name) already exists. Nothing is ever replaced.", next: "Pass --name with another name.")
        }
        var used: [String: JSONValue] = ["format": .string(format)]
        switch format {
        case "pc2": used["motion"] = .string(file.project.sequences[options.motion].name); used["pushOut"] = .bool(options.pushOut)
        case "runtime": used["metal"] = .bool(options.metal)
        case "nclothmodel": break
        default: used["body"] = .bool(options.body)
        }
        let origin = await originNote(asset, sha256: hash, state: state, command: "cloth.export", settings: .object(used),
                                      rights: rights(asset, format: format), data: [format: convention(format)], in: project)
        let result: JSONValue = .object(["files": .array(names.map { .string("\(folder)/\($0)") }), "origin": origin])
        let warnings = stateWarnings(asset, state) + warnings(format, asset, file, options)
        if context.dryRun { return CommandOutput(result, warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        _ = try write(format, file, name: stem, options, to: staging)
        guard try FileHash.sha256(of: url) == hash else {
            throw CommandError("asset.changedOutside", "\"\(asset.name)\" changed during the export.", next: "Export it again.")
        }
        for note in notes { try origin.data(pretty: true).write(to: staging.appending(path: note)) }
        let outputs = try await project.publishExport((names + notes).map { (staging.appending(path: $0), $0) }, profile: profile)
        return CommandOutput(result, outputs: outputs, warnings: warnings)
    }

    // MARK: Helpers

    private static func motion(_ name: String?, in project: ClothProject) throws -> Int {
        guard let name else { return 0 }
        if let i = project.sequences.firstIndex(where: { $0.name == name }) { return i }
        throw CommandError("usage.badChoice", "There is no motion \"\(name)\".", next: "There is: \(project.sequences.map(\.name).joined(separator: ", ")).")
    }

    private static func readBack(_ asset: Asset, in project: any ProjectAccess) throws -> OutputFile {
        let url = project.url(of: asset)
        return OutputFile(path: asset.path, size: ClothFile.size(of: url), sha256: try FileHash.sha256(of: url))
    }

}
