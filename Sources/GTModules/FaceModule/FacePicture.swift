import FaceAnimationStudioKit
import Foundation
import GTCore

extension FaceModule {
    /// The tool's three stages: the whole face, a face that moves only its mouth, and all 52 channels as bars.
    static let views = ["face", "visemes", "channels"]

    /// `time` is in seconds. Without one, it is a quarter into the line.
    static func picture(_ project: Project, view: String, time: Double?, head: FaceHead? = nil, maxPixel: Int) throws -> Data {
        do {
            let session = try Engine.Session(project)
            let progress = time.map { min(1, max(0, $0 / session.duration)) } ?? 0.25
            if let head {
                return try png(session.preview(rig: head.rig, time: progress, fit: head.fit).mesh, side: maxPixel)
            }
            return try png(session.preview(mode: views.firstIndex(of: view) ?? 0, time: progress).mesh, side: maxPixel)
        } catch let error as CommandError { throw error } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("face.cannotPreview", "This face has no picture: \(error.localizedDescription)", next: "Run face.check on it.")
        }
    }

    /// Seen from the front, as in the editor at first. Drawn on the CPU with the camera and shading of the tool's Scene.metal, without a head's pictures.
    static func png(_ mesh: Mesh, side: Int) throws -> Data {
        try PreviewPicture.studio(corners: mesh.vertices.count, side: side) { (mesh.vertices[$0].position, mesh.vertices[$0].normal, mesh.vertices[$0].color) }
    }

    static func savePreview(_ png: Data, label: String, _ project: any ProjectAccess) throws -> OutputFile { try PreviewFiles.save(png, label: label, project) }
}
