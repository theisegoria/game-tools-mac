import Foundation
import GTCore
import TerrainStudioKit

extension TerrainModule {
    private static let terrainField = Field("terrain", .asset, "The landscape", required: true, position: 0)

    // MARK: Create

    static let create = Command(
        name: "terrain.create", summary: "Make a landscape, or copy in an existing .terrainproject file",
        input: Schema([Field("name", .string, "Name of the new asset", required: true, position: 0),
                       Field("from", .inputPath, "A .terrainproject file to copy, with its history"),
                       Field("heights", .inputPath, "A square height map to start from. A .pgm or .r16 is resampled to size, a .u16 keeps its own"),
                       Field("landform", .choice(Landform.allCases.map(\.rawValue)), "The shape of the ground; valley if left out"),
                       Field("size", .choice(TerrainSettings.sizes), "Samples along each side, 1 m apart; 257 if left out"),
                       Field("seed", .int, "Another seed gives another landscape", range: 0...999)]),
        output: Schema([Field("asset", .string, "Its id"), Field("facts", .object, "What is in it")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let name = try plainName(input["name"]?.stringValue ?? "", "name")
        guard !FileManager.default.fileExists(atPath: project.root.appending(path: "Assets/\(name).\(Studio.projectExtension)").path) else {
            throw CommandError("asset.exists", "There is already a landscape named \"\(name)\".", next: "Choose another name.")
        }
        var settings: [String: JSONValue] = [:], warnings: [String] = []
        var data: Data
        let file: TerrainFile
        if let path = input["from"]?.stringValue {
            let url = URL(filePath: path)
            guard url.pathExtension.lowercased() == Studio.projectExtension else {
                throw CommandError("usage.wrongFile", "\(url.lastPathComponent) is not a .\(Studio.projectExtension) file.", next: "Pass --heights for a height map.")
            }
            file = try TerrainFile(url)
            data = try Data(contentsOf: url)
            warnings = linkedFileWarnings(file.history.references.map(\.path))
            settings["from"] = .string(url.lastPathComponent)
        } else {
            var new = Project()
            new.name = name
            file = try TerrainFile(new: new)
            data = try file.history.encoded()
        }
        var next = file.project
        if let path = input["heights"]?.stringValue {
            let url = URL(filePath: path)
            guard Engine.inputExtensions.contains(url.pathExtension.lowercased()) else {
                throw CommandError("usage.wrongFile", "\(url.lastPathComponent) is not a height map.", next: "Give a .pgm, .r16 or .u16 file.")
            }
            do { next = try Engine.importing(Data(contentsOf: url), named: url.lastPathComponent, into: next) } catch {
                throw CommandError("usage.badHeights", "\(url.lastPathComponent) cannot be used: \(error.localizedDescription)", next: url.pathExtension.lowercased() == "u16"
                                   ? "Give a square map of 65, 129, 257, 513, 1025 or 2049 samples a side." : "Give a square map of 2 to 4097 samples a side.")
            }
            next.name = name
            settings["heights"] = .string(url.lastPathComponent)
        }
        for (key, value) in [("landform", input["landform"]?.stringValue), ("size", input["size"]?.stringValue), ("seed", input["seed"]?.intValue.map(String.init))] {
            guard let value else { continue }
            _ = try TerrainSettings.apply(key, value, to: &next)
            settings[key] = .string(value)
        }
        if let path = input["heights"]?.stringValue, let map = next.input, !next.usesCentimetres, let side = mapSide(map, path), side != next.samplesPerSide {
            warnings.append("\(URL(filePath: path).lastPathComponent) has \(side) samples a side and the landscape \(next.samplesPerSide), so the heights were resampled. Pass --size for another size.")
        }
        // Read the exact bytes that will be stored.
        let result: TerrainFile
        do {
            if next != file.project { data = try file.changed(to: next, step: "Import") }
            result = try TerrainFile(data: data)
        } catch { throw invalid(error) }
        if context.dryRun { return CommandOutput(.object(["facts": facts(result)]), warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: "\(name).\(Studio.projectExtension)")
        try data.write(to: staged, options: .withoutOverwriting)
        let asset = try await project.add(staged: staged, name: name, kind: kindID, tool: toolID,
                                          origin: Origin(command: "terrain.create", settings: .object(settings)), caller: context.caller)
        return CommandOutput(.object(["asset": .string(asset.id), "facts": facts(try TerrainFile(project.url(of: asset)))]),
                             outputs: [try readBack(asset, in: project)], warnings: warnings)
    }

    /// Samples along each side of a .pgm or .r16 map that the tool has already accepted.
    private static func mapSide(_ data: Data, _ path: String) -> Int? {
        guard path.lowercased().hasSuffix(".pgm") else { return Int(Double(data.count / 2).squareRoot()) }
        // "P5 257 257 65535", with comments from # to the end of a line.
        let lines = String(decoding: data.prefix(4096), as: UTF8.self).split(omittingEmptySubsequences: false) { $0.isNewline }
        let words = lines.map { $0.prefix { $0 != "#" } }.joined(separator: " ").split { $0.isWhitespace }
        return words.count > 1 ? Int(words[1]) : nil
    }

    // MARK: Inspect and check

    static let inspect = Command(
        name: "terrain.inspect", summary: "Show the controls, strokes, plants, caves and history of a landscape",
        input: Schema([terrainField]), output: Schema([Field("facts", .object, "What is in it"), Field("state", .string, "Whether the file is current")]), effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["terrain"]?.stringValue, kinds: [kindID])
        return CommandOutput(.object(["asset": .string(asset.id), "facts": facts(try TerrainFile(url)), "state": .string(state.rawValue)]),
                             warnings: stateWarnings(asset, state))
    }

    static let check = Command(
        name: "terrain.check", summary: "Check that a landscape opens, keeps a sound history and can be built",
        input: Schema([terrainField, Field("full", .bool, "Build it at its full size, which takes longer", default: false)]),
        output: Schema([Field("metrics", .object, "What the tool measured, such as the peak and the rivers"), Field("triangles", .int, "Triangles in the preview")]),
        effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["terrain"]?.stringValue, kinds: [kindID])
        let file = try TerrainFile(url)
        let view: Preview
        do {
            try file.history.verifyPayloads { _ = try Project.read($0) }
            // Caves are always built at full size. Mode 4 would train a network, so it is never used here.
            view = try file.project.volume?.active.isEmpty == false ? Engine.volumePreview(file.project)
                : Engine.preview(file.project, mode: input["full"]?.boolValue == true ? 5 : 0, time: 0.25)
        } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("terrain.checkFailed", "\"\(asset.name)\": \(error.localizedDescription)", next: "Run terrain.inspect, then fix it with terrain.set.")
        }
        return CommandOutput(.object([
            "metrics": .object(Dictionary(view.metrics.map { ($0.0, .string($0.1)) }) { a, _ in a }), "triangles": .int(view.mesh.vertices.count / 3),
        ]), warnings: stateWarnings(asset, state) + file.history.warnings)
    }

    // MARK: Set

    static let set = Command(
        name: "terrain.set", summary: "Change one control, stroke or plant layer of a landscape",
        input: Schema([terrainField,
                       Field("setting", .string, "Such as rain, size, landform, stroke.1.strength or scatter.ground-cover.density", required: true, position: 1),
                       Field("value", .string, "The new value", required: true, position: 2)]),
        output: Schema([Field("before", .string, "The old value"), Field("changed", .bool, "False when it already had this value")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["terrain"]?.stringValue, kinds: [kindID])
        guard state != .changedOutside else {
            throw CommandError("asset.changedOutside", "Another program changed \(asset.name).", next: "Accept the change first. Nothing was overwritten.")
        }
        let setting = input["setting"]?.stringValue ?? "", value = input["value"]?.stringValue ?? ""
        let file = try TerrainFile(url)
        var next = file.project
        let before = try TerrainSettings.apply(setting, value, to: &next)
        let changed = next != file.project
        let result: JSONValue = .object(["asset": .string(asset.id), "setting": .string(setting), "value": .string(value), "before": before, "changed": .bool(changed)])
        let data: Data
        do { data = try file.changed(to: next, step: "Set \(setting)"); _ = try TerrainFile(data: data) } catch { throw invalid(error) }
        let warnings = stateWarnings(asset, state)
        guard changed, !context.dryRun else { return CommandOutput(result, warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: url.lastPathComponent)
        try data.write(to: staged, options: .withoutOverwriting)
        let origin = Origin(command: "terrain.set", settings: .object(["setting": .string(setting), "value": .string(value)]), sources: asset.origin?.sources ?? [])
        let saved = try await project.replace(asset.id, staged: staged, origin: origin, caller: context.caller)
        return CommandOutput(result, outputs: [try readBack(saved, in: project)], warnings: warnings)
    }

    // MARK: Preview

    static let preview = Command(
        name: "terrain.preview", summary: "Make a small picture of a landscape from above",
        input: Schema([terrainField, Field("view", .choice(TerrainModule.views), "What the colors show", default: "shaded"),
                       Field("maxPixel", .int, "Longest side in pixels", default: 257, range: 16...1024)]),
        output: Schema([Field("view", .string, "What the colors show")]), effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["terrain"]?.stringValue, kinds: [kindID])
        let view = input["view"]?.stringValue ?? "shaded"
        let png = try picture(try TerrainFile(url).project, view: view, maxPixel: input["maxPixel"]?.intValue ?? 257)
        let outputs = context.dryRun ? [] : [try savePreview(png, label: "\(asset.id)-\(view)", project)]
        return CommandOutput(.object(["view": .string(view)]), outputs: outputs, warnings: stateWarnings(asset, state))
    }

    // MARK: Export

    static let export = Command(
        name: "terrain.export", summary: "Write files a game can load: a terrain folder, height and weight maps, or traversal maps",
        input: Schema([terrainField,
                       Field("format", .choice(["terrain", "maps", "traversal"]), "terrain has everything, with a glTF mesh", default: "terrain"),
                       Field("mesh", .choice(TerrainMesh.sides.map(String.init)), "Vertices along each side of the mesh; terrain only"),
                       Field("glb", .bool, "Also write the mesh as scene.glb; terrain only", default: false),
                       Field("maxGrade", .int, "Steepest slope one can walk, in percent; traversal only", range: 0...1000),
                       Field("maxDepth", .int, "Deepest water one can cross, in millimeters; traversal only", range: 0...65535),
                       Field("profile", .string, "Folder inside Exports", default: "terrain"),
                       Field("name", .string, "Name of the folder; the asset's name if left out")]),
        output: Schema([Field("file", .string, "Where it is"), Field("origin", .object, "Tool, sources and licenses")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let format = input["format"]?.stringValue ?? "terrain"
        let given = ["mesh": "terrain", "maxGrade": "traversal", "maxDepth": "traversal"].filter { input[$0.key].map { $0 != .null } ?? false }
        if let wrong = given.first(where: { $0.value != format })?.key ?? (format != "terrain" && input["glb"]?.boolValue == true ? "glb" : nil) {
            throw CommandError("usage.notUsed", "\(wrong) is not used by the \(format) format.", next: "Leave it out, or choose another --format.")
        }
        let (asset, url, state) = try await project.asset(input["terrain"]?.stringValue, kinds: [kindID])
        let profile = try plainName(input["profile"]?.stringValue ?? "terrain", "profile")
        let stem = try plainName(input["name"]?.stringValue ?? asset.name, "name")
        let ending = endings[format]!
        let name = stem.lowercased().hasSuffix(ending.lowercased()) ? stem : stem + ending
        let note = "\(name).origin.json", folder = "Exports/\(profile)"
        for file in [name, note] where FileManager.default.fileExists(atPath: project.root.appending(path: "\(folder)/\(file)").path) {
            throw CommandError("export.exists", "\(folder)/\(file) already exists. Nothing is ever replaced.", next: "Pass --name with another name.")
        }
        // Hash and build the same bytes.
        let hash = try FileHash.sha256(of: url)
        let terrain = try TerrainFile(url).project
        var settings: [String: JSONValue] = ["format": .string(format)]
        let mesh = TerrainMesh(side: Int(input["mesh"]?.stringValue ?? "") ?? 65, binary: input["glb"]?.boolValue ?? false)
        let grade = input["maxGrade"]?.intValue ?? 35, depth = input["maxDepth"]?.intValue ?? 450   // the tool's own defaults
        switch format {
        case "terrain": settings["mesh"] = .int(mesh.side); settings["glb"] = .bool(mesh.binary)
        case "traversal": settings["maxGrade"] = .int(grade); settings["maxDepth"] = .int(depth)
        default: break
        }
        if format == "terrain", mesh.side > terrain.samplesPerSide {
            throw CommandError("usage.outOfRange", "The mesh cannot be finer than the landscape, which has \(terrain.samplesPerSide) samples a side.", next: "Pass a smaller --mesh.")
        }
        let origin = await originNote(asset, sha256: hash, state: state, command: "terrain.export", settings: .object(settings),
                                      data: [format: convention(terrain, format)], in: project)
        let result: JSONValue = .object(["file": .string("\(folder)/\(name)"), "origin": origin])
        var warnings = stateWarnings(asset, state)
        if let warning = locationWarning(terrain, format) { warnings.append(warning) }
        if context.dryRun { return CommandOutput(result, warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: name), stagedNote = staging.appending(path: note)
        try write(terrain, asset, format: format, to: staged, mesh: mesh, grade: grade, depth: depth)
        try origin.data(pretty: true).write(to: stagedNote)
        let outputs = try await project.publishExport([(staged, name), (stagedNote, note)], profile: profile)
        return CommandOutput(result, outputs: outputs, warnings: warnings)
    }

    // MARK: Helpers

    private static func invalid(_ error: any Error) -> CommandError {
        (error as? CommandError).flatMap { $0.code == "terrain.unreadable" ? nil : $0 }
            ?? CommandError("terrain.invalid", "That would break the landscape: \(error.localizedDescription)", next: "Run terrain.inspect to see the current values.")
    }

    private static func readBack(_ asset: Asset, in project: any ProjectAccess) throws -> OutputFile {
        let url = project.url(of: asset)
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        return OutputFile(path: asset.path, size: size, sha256: try FileHash.sha256(of: url))
    }

}
