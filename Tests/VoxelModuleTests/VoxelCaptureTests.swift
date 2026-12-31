import Foundation
import GTCore
import Testing
import VoxelOctreeBakerKit
@testable import VoxelModule

extension VoxelModuleTests {
    @Test func aVoxelScanBecomesAVoxelProject() async throws {
        let folder = try CaptureFolder(), block = examples.appending(path: "Block.voxelscan", directoryHint: .isDirectory)
        let made = try await checkCapture(block, damaged: folder.damaged(block, "scene.gltf"), by: VoxelModule.self, kind: "voxel", asset: "voxel")
        #expect(made.settings["mode"]?.stringValue != nil && (made.settings["triangles"]?.intValue ?? 0) > 0)
        // The same project as voxel.create makes from it.
        let b = try await Bench()
        _ = try await b.ok("voxel.create", ["name": "Taken", "mesh": .string(block.path)])
        #expect(try Data(contentsOf: b.file("Assets/Taken.svoproject")) == Data(contentsOf: made.stored))
        await b.project.close()
    }
}
