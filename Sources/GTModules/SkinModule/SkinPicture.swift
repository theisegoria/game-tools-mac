import Foundation
import GTCore
import simd
import StudioKit

extension SkinModule {
    static let views = ["character", "lattice", "linear", "dual", "solve"]

    /// The same meshes as the tool's Character, Lattice and Solve workspaces. Nothing is trained.
    static func picture(_ project: Project, view: String, maxPixel: Int) throws -> Data {
        var project = project
        project["overlay"] = 0
        project["shoulder"] = 0
        do {
            let page = view == "character" ? 0 : view == "lattice" ? 1 : 2
            let panes = try Engine.stage(project, page: page, mode: 0, time: 0).panes
            return try png(panes[page < 2 ? 0 : views.firstIndex(of: view)! - 2], side: maxPixel)
        } catch let error as CommandError { throw error } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("skin.cannotPreview", "This skin has no picture: \(error.localizedDescription)", next: "Run skin.check on it.")
        }
    }

    /// The learned skin at the largest bend.
    static func picture(_ training: SkinTraining, maxPixel: Int) throws -> Data {
        do {
            let (points, triangles) = try training.learnedPose()
            let low = points.reduce(points[0], simd_min), high = points.reduce(points[0], simd_max)
            let scale = 1.68 / max(0.001, (high - low).max()), center = (low + high) / 2
            var mesh = Mesh()
            for t in triangles { mesh.triangle((points[t.x] - center) * scale, (points[t.y] - center) * scale, (points[t.z] - center) * scale, SIMD3(0.98, 0.42, 0.3)) }
            return try png(mesh, side: maxPixel)
        } catch let error as CommandError { throw error } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("skin.cannotPreview", "This training has no picture: \(error.localizedDescription)", next: "Run skin.train again.")
        }
    }

    /// The editor's first view of a mesh, drawn on the CPU with the camera and shading of the tool's Scene.metal.
    static func png(_ mesh: Mesh, side: Int) throws -> Data {
        try PreviewPicture.studio(corners: mesh.vertices.count, side: side, yaw: Float(Studio.yaw), pitch: Float(Studio.pitch)) { (mesh.vertices[$0].position, mesh.vertices[$0].normal, mesh.vertices[$0].color) }
    }

    static func savePreview(_ png: Data, label: String, _ project: any ProjectAccess) throws -> OutputFile { try PreviewFiles.save(png, label: label, project) }
}
