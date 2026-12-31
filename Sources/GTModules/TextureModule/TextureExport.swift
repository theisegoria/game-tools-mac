import Foundation
import GTCore
import NeuralTextureKit

/// For project.export: "source" is the .ntex a game's shader reads, "png" the same pictures as texture.decode at full size.
extension TextureModule: ExportingModule {
    public static let exporters = [AssetExporter(kind: kindID, formats: ["source", "png"]) { request in
        // Read in both cases, so a damaged file is never passed on.
        let model = try model(at: request.source)
        // These pictures are for no engine in particular, so they stay +y unless a person chose -y.
        let greenDown = request.profile.normalY == .minus
        if request.format == "source" { try request.copySource() } else {
            let folder = request.folder.appending(path: "\(request.name)-maps-mip0")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try writeMaps(model, mip: 0, stem: request.name, to: folder, greenDown: greenDown)
        }
        let rights = await rights(request.asset, in: request.project)
        // Training turns every normal map to +y. Only the pictures can be written the other way.
        let hasNormals = model.layout.roles.contains(where: isNormal)
        return ExportResult(commercialUse: rights.commercialUse, licenses: rights.licenses,
                            data: hasNormals ? DataConvention(normalY: request.format == "png" && greenDown ? .minus : .plus) : nil)
    }]

    static func isNormal(_ role: ChannelRole) -> Bool { role == .normal || role == .bentNormal }

    /// Every channel as a PNG.
    static func writeMaps(_ model: NeuralTextureModel, mip: Int, stem: String, to folder: URL, greenDown: Bool = false) throws {
        let decoded = model.decodeMip(mip)
        for role in model.layout.roles {
            try Task.checkCancellation()
            try writePNG(model, role: role, mip: mip, decoded: decoded, to: folder.appending(path: "\(stem)_\(role.rawValue)_mip\(mip).png"),
                         flipGreen: greenDown && isNormal(role))
        }
    }

    /// The terms are those of the material it was trained from.
    static func rights(_ asset: Asset, in project: any ProjectAccess) async -> Rights {
        // Written down when the training was asked for. Nothing that happens to the material later turns a "no" into something else.
        if let trained = Rights(asset.origin?.settings, part: "picture"), trained.commercialUse == .no { return trained }
        for source in asset.origin?.sources ?? [] {
            // Say nothing about a material that is no longer the one it was trained from.
            guard let material = try? await project.asset(source.asset), material.sha256 == source.sha256 else { continue }
            return rights(ofMaterial: material, at: project.url(of: material))
        }
        return Rights([PartLicense(part: "picture", license: "unknown")])
    }

    static func rights(ofMaterial material: Asset, at folder: URL) -> Rights {
        let settings = material.origin?.settings
        let rights = Rights(settings, part: "picture") ?? Rights([PartLicense(part: "picture", license: "unknown")])
        let manifest = (try? Data(contentsOf: folder.appending(path: "manifest.json"))).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
        // Made with Material Lab's learned model, whose weights may not be used commercially. Its module says the same.
        let learned = (manifest?["guide_normals"]?["weights_sha256"]?.stringValue).map { $0 != "unknown" } ?? false
        guard learned || settings?["baseColorUsedLearnedModel"]?.boolValue == true else { return rights }
        return rights.adding(Rights([PartLicense(part: "learned normals", license: "CC-BY-NC-SA-4.0")], commercialUse: .no))
    }
}
