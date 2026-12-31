import Foundation
import GTCore
import NeuralClothKit
import simd

extension ClothModule {
    static let views = ["trained", "skinned"]

    /// The body and the garment at one frame of a motion, from the first view of the tool's window. Drawn on the CPU.
    static func picture(_ file: ClothFile, view: String? = nil, motion: Int = 0, frame: Int? = nil, maxPixel: Int) throws -> Data {
        let project = file.project, frames = project.sequences[motion].frameCount
        do {
            let playback = try ClothPlayback(project: project, sequence: motion, model: view == "skinned" ? nil : file.model)
            // The first frame is often the rest pose, which shows no folds.
            let pose = try playback.pose(at: frame ?? frames / 4)
            return try png([(pose.body, project.body.triangles, SIMD3(0.42, 0.42, 0.46)), (pose.garment, project.garment.triangles, SIMD3(0.29, 0.25, 0.78))], side: maxPixel)
        } catch let error as CommandError { throw error } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("cloth.cannotPreview", "This cloth has no picture: \(text(error))", next: "Run cloth.check on it.")
        }
    }

    private static func png(_ meshes: [(points: [SIMD3<Float>], triangles: [SIMD3<UInt32>], color: SIMD3<Float>)], side: Int) throws -> Data {
        guard let box = ViewportGeometry.bounds(meshes.flatMap(\.points)), box.min.x.isFinite, box.max.x.isFinite else {
            throw CommandError("cloth.cannotPreview", "This cloth has no picture: its points are not numbers.", next: "Run cloth.check on it.")
        }
        var camera = OrbitCamera()
        camera.frame(min: box.min, max: box.max)
        let (_, _, forward) = camera.basis, eye = camera.eye, size = SIMD2<Float>(repeating: Float(side))
        let light = simd_normalize(SIMD3<Float>(0.35, 0.8, 0.6))
        // 1 / depth is linear on the screen, and here the smallest wins.
        var canvas = PreviewPicture.Canvas(side: side, background: SIMD3(0.012, 0.012, 0.03), near: -.infinity, far: 0)
        for mesh in meshes {
            let normals = Kinematics.vertexNormals(mesh.points, triangles: mesh.triangles)
            let shade = zip(mesh.points, normals).map { point, normal in
                // Lit from both sides: a garment is open.
                let n = simd_dot(normal, point - eye) > 0 ? -normal : normal
                return 0.3 + 0.8 * max(0, simd_dot(n, light))
            }
            let screen = mesh.points.map { point -> SIMD3<Float>? in
                camera.project(point, viewSize: size).map { SIMD3($0, -1 / simd_dot(point - eye, forward)) }
            }
            for t in mesh.triangles {
                let (i, j, k) = (Int(t.x), Int(t.y), Int(t.z))
                guard let a = screen[i], let b = screen[j], let c = screen[k] else { continue }
                try canvas.triangle(a, b, c, color: mesh.color, shade: SIMD3(shade[i], shade[j], shade[k]))
            }
        }
        return try canvas.png()
    }

    static func savePreview(_ png: Data, label: String, _ project: any ProjectAccess) throws -> OutputFile { try PreviewFiles.save(png, label: label, project) }
}
