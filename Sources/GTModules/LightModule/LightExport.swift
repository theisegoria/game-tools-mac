import Foundation
import GTCore

/// For project.export: the same files as light.export writes. Nothing is baked.
extension LightModule: ExportingModule {
    public static let exporters = [
        AssetExporter(kind: kindID, formats: ["source"]) { request in
            _ = try LightFile(request.source)
            try request.copySource()
            let rights = rights(request.asset, format: request.format)
            return ExportResult(commercialUse: rights.commercialUse, licenses: rights.licenses)
        },
        AssetExporter(kind: bakeKind, formats: ["source", "nlight", "folder"]) { request in
            let bake = try openBake(request.source)
            if request.format == "source" { try request.copySource() } else if request.format == "nlight", bake.manifest.what == .door {
                // One door study must not stop the export of everything else.
                return ExportResult(warnings: ["\(request.asset.name): a door study has no single field for a game. Only its origin file was written."])
            } else if request.format == "folder", !FileManager.default.fileExists(atPath: bake.folder.path) {
                return ExportResult(warnings: ["\(request.asset.name): this bake ended without its \(bake.folder.lastPathComponent) folder. Only its origin file was written."])
            } else {
                for file in try exports(bake, request.asset, format: request.format, stem: request.name) {
                    try FileManager.default.copyItem(at: file.source, to: request.folder.appending(path: file.name))
                }
            }
            let rights = rights(request.asset, format: request.format)
            // Positions keep the scene's own axes and scale, with Y up and meters as in glTF.
            return ExportResult(commercialUse: rights.commercialUse, licenses: rights.licenses, data: .yUpMeters)
        },
    ]

    /// The scene is the person's own, and only they know its terms. A bake's folder also holds the tool's decoders.
    static func rights(_ asset: Asset, format: String) -> Rights {
        let scene = Rights(asset.origin?.settings, part: "scene") ?? Rights()
        guard asset.kind == bakeKind, format != "nlight" else { return scene }
        return Rights(scene.licenses + [PartLicense(part: "\(descriptor.name) decoders", license: "Apache-2.0")], commercialUse: scene.commercialUse)
    }

    /// The bake's own files under their new names, the main one first. Nothing is baked or changed.
    static func exports(_ bake: LightBake, _ asset: Asset, format: String, stem: String) throws -> [(source: URL, name: String)] {
        let files = format == "folder" ? [(bake.folder, stem)] : bake.gameFiles().map { ($0.file, "\(stem).\($0.fileExtension)") }
        guard let main = files.first else {
            throw CommandError("light.noField", "\"\(asset.name)\" is a door study, which has no single field.", next: "Pass --format folder.")
        }
        guard FileManager.default.fileExists(atPath: main.0.path) else {
            throw CommandError("light.unreadableBake", "\"\(asset.name)\" is incomplete.", next: "Run light.bake again.")
        }
        return files
    }
}
