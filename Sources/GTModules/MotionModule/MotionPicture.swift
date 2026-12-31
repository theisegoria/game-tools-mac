import Foundation
import GTCore
import NeuralMotionStudioKit

extension MotionModule {
    static let views = ["clip", "match"]

    /// The skeleton as the tool's Clips or Match page shows it at first. `match` is the classical controller, which needs no training.
    static func picture(_ project: Project, view: String, time: Double, maxPixel: Int) throws -> Data {
        do {
            let frame = try Engine.stage(project.withoutHistory, page: view == "match" ? 2 : 1, mode: 0, time: time, session: MotionCache())
            guard let mesh = frame.panes.first else { throw StudioError("The motion is empty.") }
            return try png(mesh, side: maxPixel)
        } catch let error as CommandError { throw error } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("motion.cannotPreview", "This motion has no picture: \(error.localizedDescription)", next: "Run motion.check on it.")
        }
    }

    /// Drawn on the CPU with the camera and shading of the tool's Scene.metal.
    private static func png(_ mesh: Mesh, side: Int) throws -> Data {
        try PreviewPicture.studio(corners: mesh.vertices.count, side: side, yaw: Float(Studio.yaw), pitch: Float(Studio.pitch), background: SIMD3(0.009, 0.009, 0.012)) { (mesh.vertices[$0].position, mesh.vertices[$0].normal, mesh.vertices[$0].color) }
    }

    static func savePreview(_ png: Data, label: String, _ project: any ProjectAccess) throws -> OutputFile { try PreviewFiles.save(png, label: label, project) }
}
