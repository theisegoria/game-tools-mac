import Foundation
import GTCore
import VoxelOctreeBakerKit

extension VoxelModule {
    /// In the order of the tool's cutaway modes.
    static let views = ["shaded", "normals", "chunks", "depth"]

    /// The tool's coarse cutaway of a mesh, at most 40 cells wide. A baked octree is drawn by the tool itself.
    static func picture(_ project: Project, view: String, maxPixel: Int) throws -> Data {
        guard !project.isTerrain else {
            throw CommandError("usage.needsBake", "Terrain has no picture before it is baked.", next: "Run voxel.bake, then pass the bake.")
        }
        do {
            if project.isOctree, let bytes = project.input {
                guard view == "shaded" else { throw onlyShaded(view) }
                return try inTemporaryFolder { folder in
                    let file = folder.appending(path: "Octree.svo")
                    try bytes.write(to: file)
                    return try rendered(file, in: folder, side: maxPixel)
                }
            }
            return try png(Engine.preview(project, mode: views.firstIndex(of: view) ?? 0, time: 0.25).mesh, side: maxPixel)
        } catch is CancellationError { throw CancellationError() } catch let error as CommandError { throw error } catch {
            throw CommandError("voxel.cannotPreview", "This project has no picture: \(error.localizedDescription)", next: "Run voxel.check on it.")
        }
    }

    static func picture(bake: URL, view: String = "shaded", maxPixel: Int) throws -> Data {
        guard view == "shaded" else { throw onlyShaded(view) }
        do { return try inTemporaryFolder { try rendered(bake, in: $0, side: maxPixel) } } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("voxel.cannotPreview", "This bake has no picture: \(error.localizedDescription)", next: "Run voxel.bake again.")
        }
    }

    private static func onlyShaded(_ view: String) -> CommandError {
        CommandError("usage.notUsed", "A baked octree has no \"\(view)\" picture.", next: "Pass --view shaded.")
    }

    private static func inTemporaryFolder<T>(_ body: (URL) throws -> T) throws -> T {
        let folder = FileManager.default.temporaryDirectory.appending(path: "gametools-voxel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        return try body(folder)
    }

    /// The tool's `render` command, as a PNG. Its colors are already sRGB.
    private static func rendered(_ file: URL, in folder: URL, side: Int) throws -> Data {
        let output = folder.appending(path: "view.ppm"), side = min(2048, max(8, side))
        _ = try Engine.run(["render", file.path, "--width", String(side), "--out", output.path])
        let picture = try Data(contentsOf: output)
        guard picture.count > side * side * 3 else { throw StudioError("The picture is incomplete.") }
        var pixels = Data(capacity: side * side * 4)
        let colors = [UInt8](picture.suffix(side * side * 3))
        for i in stride(from: 0, to: colors.count, by: 3) { pixels.append(contentsOf: [colors[i], colors[i + 1], colors[i + 2], 255]) }
        return try PreviewPicture.png(rgba: pixels, side: side)
    }

    /// The editor's first view of the cutaway, drawn on the CPU with the camera and shading of the tool's Scene.metal.
    private static func png(_ mesh: Mesh, side: Int) throws -> Data {
        try PreviewPicture.studio(corners: mesh.vertices.count, side: side, yaw: Float(Studio.yaw), pitch: Float(Studio.pitch)) { (mesh.vertices[$0].position, mesh.vertices[$0].normal, mesh.vertices[$0].color) }
    }

    static func savePreview(_ png: Data, label: String, _ project: any ProjectAccess) throws -> OutputFile { try PreviewFiles.save(png, label: label, project) }
}
