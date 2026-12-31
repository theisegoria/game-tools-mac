import Foundation
import GTCore
import NeuralClothKit

/// For project.export: the same files as cloth.export writes. Nothing is trained.
extension ClothModule: ExportingModule {
    static let formats = ["nclothmodel", "glb", "usda", "usdz", "pc2", "runtime"]
    static let needsModel: Set = ["nclothmodel", "runtime"]

    struct ExportOptions { var body = true, motion = 0, pushOut = false, metal = false }

    public static let exporters = [
        AssetExporter(kind: kindID, formats: ["source"] + formats) { request in
            let file = try ClothFile(request.source), rights = rights(request.asset, format: request.format)
            if request.format == "source" {
                try request.copySource()
                return ExportResult(warnings: file.warnings, commercialUse: rights.commercialUse, licenses: rights.licenses)
            }
            if needsModel.contains(request.format), file.model == nil {
                // One untrained cloth must not stop the export of everything else.
                return ExportResult(warnings: file.warnings + ["\(request.asset.name): not trained, so \(request.format) was left out. Run cloth.train first."])
            }
            let options = ExportOptions()
            _ = try write(request.format, file, name: request.name, options, to: request.folder)
            return ExportResult(warnings: warnings(request.format, request.asset, file, options), commercialUse: rights.commercialUse, licenses: rights.licenses,
                                data: convention(request.format))
        },
    ]

    /// The scene is the person's own, and only they know its terms. A runtime folder also holds the tool's code.
    static func rights(_ asset: Asset, format: String) -> Rights {
        let scene = Rights(asset.origin?.settings, part: "scene") ?? Rights()
        guard format == "runtime" else { return scene }
        return Rights(scene.licenses + [PartLicense(part: "\(descriptor.name) runtime", license: "Apache-2.0")], commercialUse: scene.commercialUse)
    }

    static func warnings(_ format: String, _ asset: Asset, _ file: ClothFile, _ options: ExportOptions) -> [String] {
        var warnings = file.warnings
        if file.model == nil { warnings.append("\(asset.name): not trained, so the cloth only follows the body's bones.") }
        if format == "pc2", file.project.sequences.count > 1 {
            warnings.append("\(asset.name): a point cache holds one motion, here \"\(file.project.sequences[options.motion].name)\" of \(file.project.sequences.count).")
        }
        return warnings
    }

    /// Y up and meters. The runtime is code, not data.
    static func convention(_ format: String) -> DataConvention? { ["nclothmodel", "pc2"].contains(format) ? .yUpMeters : nil }

    /// The names of the files and folders that a format makes.
    static func files(_ format: String, name: String) -> [String] {
        switch format {
        case "pc2": ["\(name).pc2", "\(name).obj"]      // the cache only holds points; the mesh they belong to goes with it
        case "runtime": ["\(name) Runtime"]
        default: ["\(name).\(format)"]
        }
    }

    /// The calls behind the tool's own export commands. Returns what it made.
    static func write(_ format: String, _ file: ClothFile, name: String, _ options: ExportOptions, to folder: URL) throws -> [String] {
        let project = file.project, names = files(format, name: name), target = folder.appending(path: names[0])
        do {
            switch format {
            case "nclothmodel":
                try FileManager.default.copyItem(at: file.url.appending(path: ClothFile.modelName), to: target)
            case "glb":
                try GLTFExporter.export(project: project, model: file.model, includeBody: options.body).write(to: target, options: .withoutOverwriting)
            case "usda", "usdz":
                try USDExporter.export(project: project, model: file.model, includeBody: options.body, packaged: format == "usdz").write(to: target, options: .withoutOverwriting)
            case "pc2":
                _ = try PointCache2.bakeFile(to: target, project: project, model: file.model, sequenceIndex: options.motion, pushOut: options.pushOut, overwrite: false)
                try PointCache2.restOBJ(project.garment).write(to: folder.appending(path: names[1]), options: .withoutOverwriting)
            default:
                // The file name of the tool's own window. A model of version 5 needs the enhanced runtime, as in the tool's command line.
                _ = try NeuralClothRuntimeExport.write(to: target, model: ("garment.nclothmodel", Data(contentsOf: file.url.appending(path: ClothFile.modelName))),
                                                       metal: options.metal, enhanced: file.model?.header.version == 5)
            }
        } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("cloth.cannotExport", "\"\(name)\" cannot be exported as \(format): \(text(error))", next: "Run cloth.check on it.")
        }
        return names
    }
}
