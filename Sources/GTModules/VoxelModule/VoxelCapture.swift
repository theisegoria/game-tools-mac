import Foundation
import GTCore
import VoxelOctreeBakerCompanionFormat
import VoxelOctreeBakerKit

extension VoxelModule {
    /// A room or an object from the Voxel Scan iPhone app.
    public static let captures = [CaptureImporter(fileExtension: VoxelScan.fileExtension, isFolder: true, kind: kindID) { capture, name, work in
        let scan = try importScan(capture, in: work), studio = scan.manifest.studio
        var next = scan.project
        next.name = name
        let file = work.appending(path: "Import.\(Studio.projectExtension)")
        try VoxelFile(new: next).history.encoded().write(to: file, options: .withoutOverwriting)
        return CaptureResult(file: file, captureID: scan.manifest.captureId, settings: ["mode": .string(studio.mode.rawValue), "triangles": .int(studio.triangleCount), "cell": .number(next["cell"])],
                               warnings: [scanWarning(capture)])
    }]

    /// The tool only links a capture that lies beside the project file, so it gets a copy in `folder`. The link is left out of the project that comes back.
    static func importScan(_ capture: URL, in folder: URL) throws -> (project: Project, manifest: VoxelScan.Manifest) {
        let copy = folder.appending(path: "Scan.\(VoxelScan.fileExtension)", directoryHint: .isDirectory), output = folder.appending(path: "Scan.\(Studio.projectExtension)")
        try FileManager.default.copyItem(at: capture, to: copy)
        try Engine.importScan(copy, to: output)
        return (try VoxelFile(output).project, try VoxelScan.read(copy).manifest)
    }

    static func scanWarning(_ capture: URL) -> String { "The project holds the scanned mesh, but no link to \(capture.lastPathComponent)." }
}
