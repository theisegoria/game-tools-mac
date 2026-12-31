import Foundation
import GTCore
import StudioKit

extension LightModule {
    /// In the order of the tool's surfaces, after the plain scene.
    static let views = ["scene", "reference", "neural", "sh2", "visibility", "sh1", "error"]

    static func picture(_ project: Project, view: String, maxPixel: Int) throws -> Data {
        guard view == "scene" else {
            throw CommandError("usage.needsBake", "The view \"\(view)\" needs a finished bake.", next: "Pass a \(bakeKind) asset, or run light.bake first.")
        }
        do {
            guard let mesh = try Engine.scenePreview(project, coverage: false).surfaces.first else { throw StudioError("The scene is empty.") }
            return try png(mesh, side: maxPixel)
        } catch let error as CommandError { throw error } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("light.cannotPreview", "This scene has no picture: \(error.localizedDescription)", next: "Run light.check on it.")
        }
    }

    static func picture(_ bake: LightBake, view: String, maxPixel: Int) throws -> Data {
        if view == "scene" { return try picture(bake.project, view: view, maxPixel: maxPixel) }
        guard bake.manifest.what == .field, let index = views.firstIndex(of: view) else {
            throw CommandError("usage.notUsed", "A \(bake.manifest.what.rawValue) bake has no \"\(view)\" view.", next: "Pass --view scene.")
        }
        do { return try png(BakedField(bake).mix(bake.project).surfaces[index - 1], side: maxPixel) } catch let error as CommandError { throw error } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("light.cannotPreview", "This bake has no picture: \(error.localizedDescription)", next: "Run light.bake again.")
        }
    }

    /// The editor's first view of a mesh, drawn on the CPU with the camera and shading of the tool's Scene.metal.
    static func png(_ mesh: Mesh, side: Int) throws -> Data {
        try PreviewPicture.studio(corners: mesh.vertices.count, side: side, yaw: Float(Studio.yaw), pitch: Float(Studio.pitch)) { (mesh.vertices[$0].position, mesh.vertices[$0].normal, mesh.vertices[$0].color) }
    }

    static func savePreview(_ png: Data, label: String, _ project: any ProjectAccess) throws -> OutputFile { try PreviewFiles.save(png, label: label, project) }
}
