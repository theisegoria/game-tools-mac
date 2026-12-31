import Foundation
import GTCore
import VoxelOctreeBakerKit

/// For project.export: the same files as voxel.export writes with its default settings. Nothing is baked.
extension VoxelModule: ExportingModule {
    /// What a game can load, and the ending of each. The first is the bake's own file.
    static let formats = ["svo", "flat", "occluders", "density", "farfield"]
    static let endings = ["svo": "svo", "flat": "flat.svo", "occluders": "svoocc", "density": "svodensity", "farfield": "svofar"]

    public static let exporters = [
        AssetExporter(kind: kindID, formats: ["source", "mesh"]) { request in
            let project = try VoxelFile(request.source).project
            var warnings: [String] = []
            if request.format == "source" { try request.copySource() } else if let bytes = project.input, let ending = Engine.recipeMeshExtension(project) {
                try bytes.write(to: request.folder.appending(path: "\(request.name).\(ending)"), options: .withoutOverwriting)
                if project["scale"] != 1 || project.morphPose != nil || !(project.edits ?? []).isEmpty {
                    warnings.append("\(request.asset.name): this is the original mesh, without the project's scale, pose and edits.")
                }
            } else {
                // One project without a mesh must not stop the export of everything else.
                warnings.append("\(request.asset.name): it holds no mesh file (\(source(project))). Only its origin file was written.")
            }
            let rights = rights(request.asset)
            return ExportResult(warnings: warnings, commercialUse: rights.commercialUse, licenses: rights.licenses)
        },
        AssetExporter(kind: bakeKind, formats: ["source"] + formats) { request in
            var warnings: [String] = []
            if ["source", "svo"].contains(request.format) {
                // Both are the bake's own file, so a profile that asks for both may get it only once.
                let name = request.format == "source" ? request.source.lastPathComponent : "\(request.name).svo", file = request.folder.appending(path: name)
                if !FileManager.default.fileExists(atPath: file.path) { try FileManager.default.copyItem(at: request.source, to: file) }
            } else {
                let facts = try bakeFacts(request.source)
                if let why = cannot(request.format, facts) {
                    warnings.append("\(request.asset.name): \(why) Only its origin file was written.")
                } else {
                    try write(request.source, request.asset, format: request.format, in: request.folder, stem: request.name, options: VoxelOptions())
                    if let note = cullingNote(request.format) { warnings.append("\(request.asset.name): \(note)") }
                }
            }
            let rights = rights(request.asset)
            // A bake keeps the axes of its mesh, with Y up as in glTF.
            return ExportResult(warnings: warnings, commercialUse: rights.commercialUse, licenses: rights.licenses, data: .yUpMeters)
        },
    ]

    /// The mesh is the person's own, and only they know its terms.
    static func rights(_ asset: Asset) -> Rights { Rights(asset.origin?.settings, part: "mesh") ?? Rights() }

    /// Why this bake has no such format, or nil.
    static func cannot(_ format: String, _ facts: JSONValue) -> String? {
        switch format {
        case "occluders", "density": facts["solid"]?.boolValue == true ? nil : "it is not a solid stream, which \(format) needs."
        case "flat": facts["version"]?.intValue == 2 ? nil : "it is not a stream, so there is nothing to flatten."
        default: nil
        }
    }

    static func cullingNote(_ format: String) -> String? {
        format == "occluders" ? "Use the boxes only to cull the voxels. They can hide visible parts of the original mesh." : nil
    }

    /// The tool's own command for each format. Returns the new files, the main one first.
    @discardableResult
    static func write(_ bake: URL, _ asset: Asset, format: String, in folder: URL, stem: String, options: VoxelOptions) throws -> [String] {
        let name = "\(stem).\(endings[format]!)", file = folder.appending(path: name)
        do {
            switch format {
            case "svo": try FileManager.default.copyItem(at: bake, to: file)
            case "flat": _ = try Engine.run(["flatten", bake.path, "--out", file.path])
            default: _ = try Engine.run([format, bake.path] + options.arguments(format) + ["--out", file.path])
            }
        } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("voxel.cannotExport", "\"\(asset.name)\" cannot be exported: \(error.localizedDescription)", next: "Try other options, or bake it again.")
        }
        return format == "occluders" ? [name, "\(stem).gltf"] : [name]
    }
}

/// Options of voxel.export. nil is the tool's own default.
struct VoxelOptions {
    var cap: Int?
    var factor: Int?
    var occupancy = false
    var level: Int?
    var merge = false

    static let owners = ["cap": "occluders", "factor": "density", "occupancy": "density", "level": "farfield", "merge": "farfield"]

    func arguments(_ format: String) -> [String] {
        switch format {
        case "occluders": cap.map { ["--cap", String($0)] } ?? []
        case "density": (factor.map { ["--factor", String($0)] } ?? []) + (occupancy ? ["--occupancy"] : [])
        case "farfield": (level.map { ["--level", String($0)] } ?? []) + (merge ? ["--merge"] : [])
        default: []
        }
    }
}
