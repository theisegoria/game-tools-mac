import Foundation
import GTCore
import StudioKit

extension LightModule {
    private static let lightField = Field("light", .asset, "The light project", required: true, position: 0)
    private static let eitherField = Field("light", .asset, "The light project or a finished bake", required: true, position: 0)

    // MARK: Create

    static let create = Command(
        name: "light.create", summary: "Make a light project, or start one from a .nlightproject or .gltf file",
        input: Schema([Field("name", .string, "Name of the new asset", required: true, position: 0),
                       Field("from", .inputPath, "A .nlightproject file to copy, with its history"),
                       Field("scene", .inputPath, "A .gltf scene with embedded buffers"),
                       Field("sceneLights", .bool, "Use the lights in the .gltf file too", default: false)]
                      + Rights.fields("scene")),
        output: Schema([Field("asset", .string, "Its id"), Field("facts", .object, "What is in it")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let name = try plainName(input["name"]?.stringValue ?? "", "name")
        guard !FileManager.default.fileExists(atPath: project.root.appending(path: "Assets/\(name).\(Studio.projectExtension)").path) else {
            throw CommandError("asset.exists", "There is already a light project named \"\(name)\".", next: "Choose another name.")
        }
        var settings: [String: JSONValue] = [:], warnings: [String] = []
        let data: Data
        let from = input["from"]?.stringValue.map { URL(filePath: $0) }, scene = input["scene"]?.stringValue.map { URL(filePath: $0) }
        let lights = input["sceneLights"]?.boolValue ?? false
        guard from == nil || scene == nil else {
            throw CommandError("usage.notUsed", "A project has only one start.", next: "Pass --from or --scene, not both.")
        }
        guard !lights || scene != nil else {
            throw CommandError("usage.notUsed", "sceneLights needs a scene.", next: "Pass --scene with a .gltf file.")
        }
        if let from {
            guard from.pathExtension.lowercased() == Studio.projectExtension else {
                throw CommandError("usage.wrongFile", "\(from.lastPathComponent) is not a .\(Studio.projectExtension) file.", next: "Pass --scene for a .gltf file.")
            }
            warnings = linkedFileWarnings(try LightFile(from).history.references.map(\.path))
            data = try Data(contentsOf: from)
            settings["from"] = .string(from.lastPathComponent)
        } else if let scene {
            // The same project as `neural-light import`, and `lights --from` after it.
            var new = Project()
            do {
                let bytes = try Data(contentsOf: scene)
                new.inputName = scene.lastPathComponent
                new.name = scene.lastPathComponent
                new.input = bytes
                _ = try Engine.scenePreview(new, coverage: false)
                if lights {
                    let found = try Project.sceneLights(gltf: bytes)
                    try new.setLights(found.lights)
                    warnings = found.skipped.map { "Skipped a light: \($0)" }
                }
                data = try new.encoded()
            } catch {
                throw CommandError("usage.badScene", "\(scene.lastPathComponent) cannot be used: \(error.localizedDescription)",
                                   next: "Give a .gltf file that holds its own buffers.")
            }
            settings["scene"] = .string(scene.lastPathComponent)
            settings["sceneLights"] = .bool(lights)
        } else {
            var new = Project()
            new.name = name
            data = try new.encoded()
        }
        // Read the exact bytes that will be stored.
        let facts = facts(try LightFile(data: data))
        if context.dryRun { return CommandOutput(.object(["facts": facts]), warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: "\(name).\(Studio.projectExtension)")
        try data.write(to: staged, options: .withoutOverwriting)
        let asset = try await project.add(staged: staged, name: name, kind: kindID, tool: toolID,
                                          origin: Origin(command: "light.create", settings: .object(settings.merging(Rights.kept(from: input)) { $1 })), caller: context.caller)
        return CommandOutput(.object(["asset": .string(asset.id), "facts": facts]), outputs: [try readBack(asset, in: project)], warnings: warnings)
    }

    // MARK: Inspect and check

    static let inspect = Command(
        name: "light.inspect", summary: "Show the controls, layers and history of a light project, or the files and errors of a bake",
        input: Schema([eitherField]), output: Schema([Field("facts", .object, "What is in it"), Field("state", .string, "Whether the file is current")]), effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["light"]?.stringValue, kinds: [kindID], or: [bakeKind])
        let facts = asset.kind == kindID ? facts(try LightFile(url)) : facts(try openBake(url))
        return CommandOutput(.object(["asset": .string(asset.id), "facts": facts, "state": .string(state.rawValue)]), warnings: stateWarnings(asset, state))
    }

    static let check = Command(
        name: "light.check", summary: "Check that a light project opens, keeps a sound history and can be baked. It does not bake",
        input: Schema([lightField]),
        output: Schema([Field("triangles", .int, "Triangles in the scene"), Field("samples", .int, "Light samples a bake would trace"),
                        Field("fieldBytes", .int, "Size of the baked field")]),
        effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["light"]?.stringValue, kinds: [kindID])
        let file = try LightFile(url)
        do {
            try file.history.verifyPayloads { _ = try Project.read($0) }
            let scene = try Engine.scenePreview(file.project, coverage: false)
            return CommandOutput(.object([
                "triangles": .int(scene.sceneTriangles), "samples": .int(scene.count), "fieldBytes": .int(Engine.byteCount(file.project)),
            ]), warnings: stateWarnings(asset, state) + file.history.warnings)
        } catch {
            throw CommandError("light.checkFailed", "\"\(asset.name)\": \(error.localizedDescription)", next: "Run light.inspect, then fix it in the editor.")
        }
    }

    // MARK: Set

    static let set = Command(
        name: "light.set", summary: "Change one control, or the gain or name of a light layer",
        input: Schema([lightField,
                       Field("setting", .string, "Such as exposure, rays, lamp0 or lamp0.name", required: true, position: 1),
                       Field("value", .string, "The new value; an empty name restores the default", required: true, position: 2)]),
        output: Schema([Field("before", .string, "The old value"), Field("changed", .bool, "False when it already had this value"),
                        Field("needsBake", .bool, "True when finished bakes no longer fit")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["light"]?.stringValue, kinds: [kindID])
        guard state != .changedOutside else {
            throw CommandError("asset.changedOutside", "Another program changed \(asset.name).", next: "Accept the change first. Nothing was overwritten.")
        }
        let setting = input["setting"]?.stringValue ?? "", value = input["value"]?.stringValue ?? ""
        let file = try LightFile(url)
        var next = file.project
        let before = try LightSettings.apply(setting, value, to: &next)
        let changed = next != file.project
        let result: JSONValue = .object(["asset": .string(asset.id), "setting": .string(setting), "value": .string(value), "before": before,
                                         "changed": .bool(changed), "needsBake": .bool(LightBake.trainingKey(next) != LightBake.trainingKey(file.project))])
        let data: Data
        do { data = try file.changed(to: next, step: "Set \(setting)"); _ = try LightFile(data: data) } catch let error as CommandError where error.code == "asset.newerVersion" { throw error } catch {
            throw CommandError("light.invalid", "That would break the project: \(error.localizedDescription)", next: "Run light.inspect to see the current values.")
        }
        let warnings = stateWarnings(asset, state)
        guard changed, !context.dryRun else { return CommandOutput(result, warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: url.lastPathComponent)
        try data.write(to: staged, options: .withoutOverwriting)
        let origin = Origin(command: "light.set", settings: .object(Rights.kept(from: asset.origin?.settings).merging(["setting": .string(setting), "value": .string(value)]) { $1 }),
                            sources: asset.origin?.sources ?? [])
        let saved = try await project.replace(asset.id, staged: staged, origin: origin, caller: context.caller)
        return CommandOutput(result, outputs: [try readBack(saved, in: project)], warnings: warnings)
    }

    // MARK: Preview

    static let preview = Command(
        name: "light.preview", summary: "Make a small picture of a scene, or of the light in a finished bake",
        input: Schema([eitherField, Field("view", .choice(views), "scene needs no bake; the others compare the ways to store light", default: "scene"),
                       Field("maxPixel", .int, "Longest side in pixels", default: 512, range: 16...1024)]),
        output: Schema([Field("view", .string, "What the picture shows")]), effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let view = input["view"]?.stringValue ?? "scene", side = input["maxPixel"]?.intValue ?? 512
        // Only a bake has the other views.
        let (asset, url, state) = try await project.asset(input["light"]?.stringValue, kinds: [view == "scene" ? kindID : bakeKind], or: [view == "scene" ? bakeKind : kindID])
        let png = asset.kind == kindID ? try picture(try LightFile(url).project, view: view, maxPixel: side)
            : try picture(try openBake(url), view: view, maxPixel: side)
        let outputs = context.dryRun ? [] : [try savePreview(png, label: "\(asset.id)-\(view)", project)]
        return CommandOutput(.object(["view": .string(view)]), outputs: outputs, warnings: stateWarnings(asset, state))
    }

    // MARK: Export

    static let export = Command(
        name: "light.export", summary: "Write a finished bake for a game: the field and its layer names, or the whole folder with decoders",
        input: Schema([Field("bake", .asset, "A finished bake from light.bake", required: true, position: 0),
                       Field("format", .choice(["nlight", "folder"]), "nlight is what a game loads; folder adds decoders and reports", default: "nlight"),
                       Field("profile", .string, "Folder inside Exports", default: "light"),
                       Field("name", .string, "Name of the file or folder; the asset's name if left out")]),
        output: Schema([Field("file", .string, "Where it is"), Field("origin", .object, "Tool, sources and licenses")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["bake"]?.stringValue, kinds: [bakeKind], next: [kindID: "Run light.bake on it first."])
        let profile = try plainName(input["profile"]?.stringValue ?? "light", "profile")
        let format = input["format"]?.stringValue ?? "nlight"
        var stem = try plainName(input["name"]?.stringValue ?? asset.name, "name")
        if format == "nlight", stem.lowercased().hasSuffix(".nlight") { stem = String(stem.dropLast(7)) }
        let hash = try FileHash.sha256(of: url)
        let files = try exports(try openBake(url), asset, format: format, stem: stem)
        let main = files[0].name, note = "\(main).origin.json", folder = "Exports/\(profile)"
        for name in files.map(\.name) + [note] where FileManager.default.fileExists(atPath: project.root.appending(path: "\(folder)/\(name)").path) {
            throw CommandError("export.exists", "\(folder)/\(name) already exists. Nothing is ever replaced.", next: "Pass --name with another name.")
        }
        let origin = await originNote(asset, sha256: hash, state: state, command: "light.export", settings: .object(["format": .string(format)]),
                                      rights: rights(asset, format: format), data: [format: .yUpMeters], in: project)
        let result: JSONValue = .object(["file": .string("\(folder)/\(main)"), "origin": origin])
        let warnings = stateWarnings(asset, state)
        if context.dryRun { return CommandOutput(result, warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        for file in files { try FileManager.default.copyItem(at: file.source, to: staging.appending(path: file.name)) }
        try origin.data(pretty: true).write(to: staging.appending(path: note))
        // The field, its names and its origin land together or not at all.
        let outputs = try await project.publishExport((files.map(\.name) + [note]).map { (staged: staging.appending(path: $0), name: $0) }, profile: profile)
        return CommandOutput(result, outputs: outputs, warnings: warnings)
    }

    // MARK: Helpers

    private static func readBack(_ asset: Asset, in project: any ProjectAccess) throws -> OutputFile {
        let url = project.url(of: asset)
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        return OutputFile(path: asset.path, size: size, sha256: try FileHash.sha256(of: url))
    }

}
