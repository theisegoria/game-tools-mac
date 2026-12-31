import Foundation
import GTCore
import StudioKit

/// For project.export: the same files as skin.export writes. Nothing is trained.
extension SkinModule: ExportingModule {
    static let trainedFormats = ["nskinmodel", "elastic", "gltf", "glb", "cloth"]

    public static let exporters = [
        AssetExporter(kind: kindID, formats: ["source", "obj"]) { request in
            if request.format == "obj" {
                try writePose(request.source, request.asset, to: request.folder.appending(path: request.name + ".obj"))
            } else {
                _ = try SkinFile(request.source)
                try request.copySource()
            }
            let rights = rights(request.asset)
            return ExportResult(commercialUse: rights.commercialUse, licenses: rights.licenses, data: convention(request.format))
        },
        AssetExporter(kind: trainingKind, formats: ["source"] + trainedFormats) { request in
            let training = try openTraining(request.source)
            if request.format == "source" { try request.copySource() } else {
                guard let file = training.file(request.format) else {
                    // One missing extra must not stop the export of everything else.
                    return ExportResult(warnings: ["\(request.asset.name): trained without \(request.format), so it was left out. Run \(trainAgain(request.format)) to get it."])
                }
                try FileManager.default.copyItem(at: file, to: request.folder.appending(path: request.name + SkinTraining.exports[request.format]!.ending))
            }
            let rights = rights(request.asset)
            return ExportResult(commercialUse: rights.commercialUse, licenses: rights.licenses, data: convention(request.format))
        },
    ]

    /// Two of the files are only made on request. The others can be missing when a stop came late or the disk was full.
    static func trainAgain(_ format: String) -> String { ["elastic", "cloth"].contains(format) ? "skin.train --\(format)" : "skin.train" }

    /// The character is the person's own, and only they know its terms.
    static func rights(_ asset: Asset) -> Rights { Rights(asset.origin?.settings, part: "character") ?? Rights() }

    /// The character's own axes, with Y up and meters as in glTF.
    static func convention(_ format: String) -> DataConvention? { ["source", "gltf", "glb"].contains(format) ? nil : .yUpMeters }

    /// The tool's own `solve` command: the soft body at the project's bend, with its contacts. It is a pose, not a trained result.
    static func writePose(_ skin: URL, _ asset: Asset, to file: URL) throws {
        do { _ = try Engine.run(["solve", skin.path, "--out", file.path]) } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("skin.cannotExport", "\"\(asset.name)\" cannot be exported: \(error.localizedDescription)", next: "Run skin.check on it.")
        }
    }
}
