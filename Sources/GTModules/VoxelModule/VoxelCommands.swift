import Foundation
import GTCore
import VoxelOctreeBakerKit

extension VoxelModule {
    private static let voxelField = Field("voxel", .asset, "The voxel project", required: true, position: 0)
    private static let eitherField = Field("voxel", .asset, "The voxel project or a finished bake", required: true, position: 0)

    // MARK: Create

    static let create = Command(
        name: "voxel.create", summary: "Make a voxel project from a mesh or a terrain folder, or copy in an existing .svoproject file",
        input: Schema([Field("name", .string, "Name of the new asset", required: true, position: 0),
                       Field("from", .inputPath, "A .svoproject file to copy, with its history, or a .svobake recipe beside its mesh"),
                       Field("mesh", .inputPath, "An .obj, .gltf, .glb or .svo file, or a .terrain or .voxelscan folder. The tool's sample if left out"),
                       Field("distanceBricks", .bool, "Read the caves of a .terrain folder as a solid volume", default: false),
                       Field("cell", .number, "Cell size in centimeters", range: 0.5...100),
                       Field("solid", .bool, "Fill the inside of a closed mesh")]
                      + Rights.fields("mesh")),
        output: Schema([Field("asset", .string, "Its id"), Field("facts", .object, "What is in it")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let name = try plainName(input["name"]?.stringValue ?? "", "name")
        guard !FileManager.default.fileExists(atPath: project.root.appending(path: "Assets/\(name).\(Studio.projectExtension)").path) else {
            throw CommandError("asset.exists", "There is already a voxel project named \"\(name)\".", next: "Choose another name.")
        }
        let from = input["from"]?.stringValue.map { URL(filePath: $0) }, mesh = input["mesh"]?.stringValue.map { URL(filePath: $0) }
        let bricks = input["distanceBricks"]?.boolValue ?? false
        guard from == nil || mesh == nil else {
            throw CommandError("usage.notUsed", "A project has only one start.", next: "Pass --from or --mesh, not both.")
        }
        guard !bricks || mesh?.pathExtension.lowercased() == "terrain" else {
            throw CommandError("usage.notUsed", "distanceBricks needs a .terrain folder.", next: "Pass one with --mesh, or leave it out.")
        }
        var settings: [String: JSONValue] = [:], warnings: [String] = []
        var data: Data
        let file: VoxelFile
        if let from {
            (data, file) = try copied(from)
            warnings = linkedFileWarnings(file.history.references.map(\.path))
            settings["from"] = .string(from.lastPathComponent)
        } else if let mesh {
            let imported = try imported(mesh, distanceBricks: bricks)
            var start = imported.project
            start.name = name
            file = try VoxelFile(new: start)
            data = try file.history.encoded()
            warnings = imported.warnings
            settings["mesh"] = .string(mesh.lastPathComponent)
            if bricks { settings["distanceBricks"] = true }
        } else {
            var new = Project()
            new.name = name
            file = try VoxelFile(new: new)
            data = try file.history.encoded()
        }
        var next = file.project
        for (key, value) in [("cell", input["cell"]?.doubleValue.map { "\($0)" }), ("solid", input["solid"]?.boolValue.map { "\($0)" })] {
            guard let value else { continue }
            _ = try VoxelSettings.apply(key, value, to: &next)
            settings[key] = input[key]
        }
        // Read the exact bytes that will be stored.
        let result: VoxelFile
        do {
            if next != file.project { data = from == nil ? try VoxelFile(new: next).history.encoded() : try file.changed(to: next, step: "Import") }
            result = try VoxelFile(data: data)
        } catch { throw invalid(error) }
        if context.dryRun { return CommandOutput(.object(["facts": facts(result)]), warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: "\(name).\(Studio.projectExtension)")
        try data.write(to: staged, options: .withoutOverwriting)
        let asset = try await project.add(staged: staged, name: name, kind: kindID, tool: toolID,
                                          origin: Origin(command: "voxel.create", settings: .object(settings.merging(Rights.kept(from: input)) { $1 })), caller: context.caller)
        return CommandOutput(.object(["asset": .string(asset.id), "facts": facts(try VoxelFile(project.url(of: asset)))]),
                             outputs: [try readBack(asset, in: project)], warnings: warnings)
    }

    /// A project file byte for byte, or the project that the tool makes from a portable recipe.
    private static func copied(_ url: URL) throws -> (Data, VoxelFile) {
        switch url.pathExtension.lowercased() {
        case Studio.projectExtension:
            let file = try VoxelFile(url)
            return (try Data(contentsOf: url), file)
        case "svobake":
            let folder = try temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let output = folder.appending(path: "Recipe.\(Studio.projectExtension)")
            do { try Engine.importRecipe(url, to: output) } catch {
                throw CommandError("usage.badRecipe", "\(url.lastPathComponent) cannot be used: \(error.localizedDescription)", next: "Keep the original mesh beside the recipe.")
            }
            return (try Data(contentsOf: output), try VoxelFile(output))
        default:
            throw CommandError("usage.wrongFile", "\(url.lastPathComponent) is not a .\(Studio.projectExtension) or .svobake file.", next: "Pass --mesh for a mesh or terrain.")
        }
    }

    private static func imported(_ url: URL, distanceBricks: Bool) throws -> (project: Project, warnings: [String]) {
        let ending = url.pathExtension.lowercased()
        guard (Engine.inputExtensions + ["voxelscan"]).contains(ending) else {
            throw CommandError("usage.wrongFile", "\(url.lastPathComponent) is not a mesh or terrain.",
                               next: "Give a \(Engine.inputExtensions.map { "." + $0 }.joined(separator: ", ")) or .voxelscan.")
        }
        do {
            guard ending == "voxelscan" else { return (try Engine.importing(url, into: Project(), distanceBricks: distanceBricks), []) }
            let folder = try temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            return (try importScan(url, in: folder).project, [scanWarning(url)])
        } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("usage.badMesh", "\(url.lastPathComponent) cannot be used: \(error.localizedDescription)", next: "Check that it opens in \(Studio.name).")
        }
    }

    private static func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "gametools-voxel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    // MARK: Inspect and check

    static let inspect = Command(
        name: "voxel.inspect", summary: "Show the source, settings, edits and history of a voxel project, or the grid of a bake",
        input: Schema([eitherField]), output: Schema([Field("facts", .object, "What is in it"), Field("state", .string, "Whether the file is current")]), effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["voxel"]?.stringValue, kinds: [kindID], or: [bakeKind])
        let facts = asset.kind == bakeKind ? try bakeFacts(url) : facts(try VoxelFile(url))
        return CommandOutput(.object(["asset": .string(asset.id), "facts": facts, "state": .string(state.rawValue)]), warnings: stateWarnings(asset, state))
    }

    static let check = Command(
        name: "voxel.check", summary: "Check that a voxel project opens, keeps a sound history and can be voxelized, or that a bake is whole. It does not bake",
        input: Schema([eitherField]),
        output: Schema([Field("metrics", .object, "What the tool measured, such as the preview cells"), Field("cells", .int, "About how many cells a bake will have")]),
        effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["voxel"]?.stringValue, kinds: [kindID], or: [bakeKind])
        var warnings = stateWarnings(asset, state)
        if asset.kind == bakeKind {
            let facts = try bakeFacts(url)
            return CommandOutput(.object(["metrics": facts, "cells": facts["cells"] ?? .null]), warnings: warnings)
        }
        let file = try VoxelFile(url)
        var metrics: [String: JSONValue] = [:], cells: Int?
        do {
            try file.history.verifyPayloads { _ = try Project.read($0) }
            if file.project.isTerrain {
                warnings.append("Terrain is only measured when it is baked.")
            } else {
                // A mesh gives a coarse grid of at most 40 cells. A baked octree is only read.
                for (key, value) in try Engine.preview(file.project, mode: 0, time: 0.25).metrics { metrics[key] = .string(value) }
                cells = try estimate(file.project)
            }
        } catch is CancellationError { throw CancellationError() } catch let error as CommandError { throw error } catch {
            throw CommandError("voxel.checkFailed", "\"\(asset.name)\": \(error.localizedDescription)", next: "Run voxel.inspect, then fix it with voxel.set.")
        }
        return CommandOutput(.object(["metrics": .object(metrics), "cells": cells.map(JSONValue.int) ?? .null]), warnings: warnings + file.history.warnings)
    }

    // MARK: Set

    static let set = Command(
        name: "voxel.set", summary: "Change one setting of a voxel project, or add or remove a solid edit",
        input: Schema([voxelField,
                       Field("setting", .string, "Such as cell, scale, solid, metal, pose, edit.add or edit.remove", required: true, position: 1),
                       Field("value", .string, "The new value; an edit is written as cut,0,1,0,0.5", required: true, position: 2)]),
        output: Schema([Field("before", .string, "The old value; for edits, how many there were"), Field("changed", .bool, "False when it already had this value")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["voxel"]?.stringValue, kinds: [kindID])
        guard state != .changedOutside else {
            throw CommandError("asset.changedOutside", "Another program changed \(asset.name).", next: "Accept the change first. Nothing was overwritten.")
        }
        let setting = input["setting"]?.stringValue ?? "", value = input["value"]?.stringValue ?? ""
        let file = try VoxelFile(url)
        var next = file.project
        let before = try VoxelSettings.apply(setting, value, to: &next)
        let changed = next != file.project
        let result: JSONValue = .object(["asset": .string(asset.id), "setting": .string(setting), "value": .string(value), "before": before, "changed": .bool(changed)])
        let data: Data
        do { data = try file.changed(to: next, step: "Set \(setting)"); _ = try VoxelFile(data: data) } catch { throw invalid(error) }
        let warnings = stateWarnings(asset, state)
        guard changed, !context.dryRun else { return CommandOutput(result, warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: url.lastPathComponent)
        try data.write(to: staged, options: .withoutOverwriting)
        let origin = Origin(command: "voxel.set", settings: .object(Rights.kept(from: asset.origin?.settings).merging(["setting": .string(setting), "value": .string(value)]) { $1 }),
                            sources: asset.origin?.sources ?? [])
        let saved = try await project.replace(asset.id, staged: staged, origin: origin, caller: context.caller)
        return CommandOutput(result, outputs: [try readBack(saved, in: project)], warnings: warnings)
    }

    // MARK: Preview

    static let preview = Command(
        name: "voxel.preview", summary: "Make a small picture of a voxel project or a finished bake",
        input: Schema([eitherField, Field("view", .choice(VoxelModule.views), "What the colors show; a bake only has shaded", default: "shaded"),
                       Field("maxPixel", .int, "Longest side in pixels", default: 256, range: 16...1024)]),
        output: Schema([Field("view", .string, "What the colors show")]), effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["voxel"]?.stringValue, kinds: [kindID], or: [bakeKind])
        let view = input["view"]?.stringValue ?? "shaded", side = input["maxPixel"]?.intValue ?? 256
        let png = asset.kind == bakeKind ? try picture(bake: url, view: view, maxPixel: side) : try picture(try VoxelFile(url).project, view: view, maxPixel: side)
        let outputs = context.dryRun ? [] : [try savePreview(png, label: "\(asset.id)-\(view)", project)]
        return CommandOutput(.object(["view": .string(view)]), outputs: outputs, warnings: stateWarnings(asset, state))
    }

    // MARK: Export

    static let export = Command(
        name: "voxel.export", summary: "Write a finished bake for a game: the octree, or occluders, density or far-field boxes made from it",
        input: Schema([Field("bake", .asset, "A finished bake from voxel.bake", required: true, position: 0),
                       Field("format", .choice(formats), "svo is the bake itself; flat turns a stream into one snapshot; occluders and density need a solid stream", default: "svo"),
                       Field("cap", .int, "Most boxes in each 16 m tile; occluders only", range: 1...2_000_000),
                       Field("factor", .int, "Voxels along each sample, a power of two; density only", range: 1...1024),
                       Field("occupancy", .bool, "Store one bit for each sample instead of a distance; density only", default: false),
                       Field("level", .int, "Octree level of the boxes; farfield only", range: 0...10),
                       Field("merge", .bool, "Join boxes that touch; farfield only", default: false),
                       Field("profile", .string, "Folder inside Exports", default: "voxel"),
                       Field("name", .string, "Name of the file; the asset's name if left out")]),
        output: Schema([Field("file", .string, "Where it is"), Field("origin", .object, "Tool, sources and licenses")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let format = input["format"]?.stringValue ?? "svo", ending = "." + endings[format]!
        for (field, owner) in VoxelOptions.owners.sorted(by: { $0.key < $1.key }) where owner != format {
            guard let given = input[field], given != .null, given != false else { continue }
            throw CommandError("usage.notUsed", "\(field) is not used by the \(format) format.", next: "Leave it out, or pass --format \(owner).")
        }
        let (asset, url, state) = try await project.asset(input["bake"]?.stringValue, kinds: [bakeKind], next: [kindID: "Run voxel.bake on it first."])
        let profile = try plainName(input["profile"]?.stringValue ?? "voxel", "profile")
        var stem = try plainName(input["name"]?.stringValue ?? asset.name, "name")
        if stem.lowercased().hasSuffix(ending) { stem = try plainName(String(stem.dropLast(ending.count)), "name") }
        let main = stem + ending, note = "\(main).origin.json", folder = "Exports/\(profile)"
        let names = [main] + (format == "occluders" ? ["\(stem).gltf"] : [])
        for name in names + [note] where FileManager.default.fileExists(atPath: project.root.appending(path: "\(folder)/\(name)").path) {
            throw CommandError("export.exists", "\(folder)/\(name) already exists. Nothing is ever replaced.", next: "Pass --name with another name.")
        }
        let options = VoxelOptions(cap: input["cap"]?.intValue, factor: input["factor"]?.intValue, occupancy: input["occupancy"]?.boolValue ?? false,
                                   level: input["level"]?.intValue, merge: input["merge"]?.boolValue ?? false)
        if let why = cannot(format, try bakeFacts(url)) {
            throw CommandError("voxel.cannotExport", "\"\(asset.name)\": \(why)", next: "Set solid on the project, then run voxel.bake --format stream.")
        }
        var settings: [String: JSONValue] = ["format": .string(format)]
        for (field, owner) in VoxelOptions.owners where owner == format { if let value = input[field], value != .null { settings[field] = value } }
        let hash = try FileHash.sha256(of: url)
        let origin = await originNote(asset, sha256: hash, state: state, command: "voxel.export", settings: .object(settings),
                                      rights: rights(asset), data: [format: .yUpMeters], in: project)
        let result: JSONValue = .object(["file": .string("\(folder)/\(main)"), "origin": origin])
        let warnings = stateWarnings(asset, state) + [cullingNote(format)].compactMap(\.self)
        if context.dryRun { return CommandOutput(result, warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        try write(url, asset, format: format, in: staging, stem: stem, options: options)
        try origin.data(pretty: true).write(to: staging.appending(path: note))
        // The files and their origin land together, or not at all.
        let outputs = try await project.publishExport((names + [note]).map { (staged: staging.appending(path: $0), name: $0) }, profile: profile)
        return CommandOutput(result, outputs: outputs, warnings: warnings)
    }

    // MARK: Helpers

    private static func invalid(_ error: any Error) -> CommandError {
        (error as? CommandError).flatMap { $0.code == "voxel.unreadable" ? nil : $0 }
            ?? CommandError("voxel.invalid", "That would break the project: \(error.localizedDescription)", next: "Run voxel.inspect to see the current values.")
    }

    private static func readBack(_ asset: Asset, in project: any ProjectAccess) throws -> OutputFile {
        let url = project.url(of: asset)
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        return OutputFile(path: asset.path, size: size, sha256: try FileHash.sha256(of: url))
    }

}
