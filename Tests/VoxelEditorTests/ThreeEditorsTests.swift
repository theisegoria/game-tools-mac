import AppKit
import GTCore
import HapticComposerKit
import HapticModule
import MetalKit
import SwiftUI
import TerrainModule
import TerrainStudioKit
import Testing
import VoxelModule
import VoxelOctreeBakerKit
@testable import HapticEditor
@testable import TerrainEditor
@testable import VoxelEditor

private let tools = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardizedFileURL

/// The app holds all three tools. They share type names, shader names and source files, so this looks for mix-ups.
@Suite(.serialized) @MainActor struct ThreeEditorsTests {
    @Test func allEditorsWorkSideBySide() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gt-three-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rules = folder.appendingPathComponent("Contacts.hapticrules"), land = folder.appendingPathComponent("Land.terrainproject")
        let cube = folder.appendingPathComponent("Cube.svoproject")
        try FileManager.default.copyItem(at: tools.appendingPathComponent("Haptic Composer/Examples/Sample.hapticrules"), to: rules)
        try FileManager.default.copyItem(at: tools.appendingPathComponent("Terrain Studio/Examples/Sample.terrainproject"), to: land)
        var project = try VoxelOctreeBakerKit.Engine.importing(tools.appendingPathComponent("Voxel Octree Baker/Examples/Cube.obj"), into: VoxelOctreeBakerKit.Project())
        project["cell"] = 25
        try project.encoded().write(to: cube)

        let undo = (haptic: UndoManager(), terrain: UndoManager(), voxel: UndoManager())
        let haptic = try HapticEditorHost(url: rules, undoManager: undo.haptic)
        let terrain = try TerrainEditorHost(url: land, undoManager: undo.terrain)
        let voxel = try VoxelEditorHost(url: cube, undoManager: undo.voxel)
        let screens = [Offscreen(haptic.view), Offscreen(terrain.view), Offscreen(voxel.view)]
        for screen in screens { await screen.settle(1.5) }
        for (screen, name) in zip(screens, ["haptic", "terrain", "voxel"]) {
            #expect(try screen.colors() > 20, "\(name)")
            try save(screen.picture(), "three-\(name)")
        }
        #expect(screens[1].metalView?.delegate is TerrainEditor.Renderer)
        #expect((screens[2].metalView?.delegate as? VoxelEditor.RayRenderer)?.mapping != nil)

        // An edit in one leaves the others alone.
        let document = try #require(voxel.model.document)
        var next = document.project
        next["cell"] = 30
        document.change(next, undo: undo.voxel, name: "Set Cell")
        #expect(voxel.isDirty && !terrain.isDirty && !haptic.isDirty)
        #expect(undo.voxel.canUndo && !undo.terrain.canUndo && !undo.haptic.canUndo)

        // None reads another's file.
        for other in [rules, land] { #expect(throws: (any Error).self) { try VoxelEditorHost(url: other, undoManager: UndoManager()) } }
        #expect(throws: (any Error).self) { try TerrainEditorHost(url: cube, undoManager: UndoManager()) }
        #expect(throws: (any Error).self) { try HapticEditorHost(url: cube, undoManager: UndoManager()) }
        haptic.close(); terrain.close(); voxel.close()
    }

    /// All three name their shaders sceneVertex and sceneFragment, with different layouts.
    @Test func eachEditorLoadsItsOwnShaders() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let app = try #require(device.makeDefaultLibrary()), land = try #require(terrainShaderLibrary(device)), own = try #require(voxelShaderLibrary(device))
        #expect(!app.functionNames.contains("rayViewport") && !land.functionNames.contains("rayViewport"))
        #expect(Set(own.functionNames).isSuperset(of: ["sceneVertex", "sceneFragment", "rayViewport", "rayViewportProbe"]))
        func view() -> MTKView {
            let view = MTKView()
            view.colorPixelFormat = .bgra8Unorm_srgb
            view.depthStencilPixelFormat = .depth32Float
            return view
        }
        try VoxelEditor.Renderer().prepare(view())
        try TerrainEditor.Renderer().prepare(view())
        try HapticEditor.Renderer().prepare(view())
    }

    /// Swift puts the module in every class name. A class that didn't would be defined twice.
    @Test func noClassIsDefinedTwice() throws {
        var count: UInt32 = 0
        let path = try #require(Bundle.main.executablePath)
        let list = try #require(objc_copyClassNamesForImage(path, &count))
        defer { free(list) }
        let names = (0..<Int(count)).map { String(cString: list[$0]) }
        #expect(names.count > 10 && Set(names).count == names.count)
        #expect(Set([NSStringFromClass(VoxelEditor.Renderer.self), NSStringFromClass(TerrainEditor.Renderer.self), NSStringFromClass(HapticEditor.Renderer.self)]).count == 3)
    }

    /// One command list for all three tools, and each tool's engine at work in this one program.
    @Test func allModulesWorkInOneProgram() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "gt-modules-\(UUID().uuidString)", directoryHint: .isDirectory)
        setenv("GAMETOOLS_STATE_DIR", folder.appending(path: "state").path, 1)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let registry = CommandRegistry(modules: [ProjectModule.self, HapticModule.self, TerrainModule.self, VoxelModule.self])
        #expect(Set(registry.commands.map(\.name)).count == registry.commands.count)
        let project = try await ProjectStore.create(at: folder.appending(path: "Game", directoryHint: .isDirectory))
        let context = CommandContext(caller: .cli, project: project, jobs: nil, dryRun: false)
        for tool in ["haptic", "terrain", "voxel"] {
            let made = await registry.run("\(tool).create", input: ["name": .string(tool)], context: context)
            #expect(made.ok, "\(tool): \(made.error as Any)")
        }
        let assets = await project.assets()
        #expect(assets.count == 3 && Set(assets.map(\.kind)).isSuperset(of: ["terrain", "voxel"]))
        for (tool, field) in [("terrain", "terrain"), ("voxel", "voxel")] {
            let seen = await registry.run("\(tool).preview", input: [field: .string(tool), "maxPixel": 64], context: context)
            #expect(seen.ok && seen.outputs.count == 1, "\(tool): \(seen.error as Any)")
        }
        await project.close()
    }

    /// The history is the same source in all tools, but their identities must differ.
    @Test func sharedCodeKeepsItsOwnIdentity() throws {
        #expect(VoxelEditor.StudioDocument.readableContentTypes != TerrainEditor.StudioDocument.readableContentTypes)
        #expect(Set([VoxelOctreeBakerKit.Studio.identifier, TerrainStudioKit.Studio.identifier, HapticComposerKit.Studio.identifier]).count == 3)
        #expect(ObjectIdentifier(VoxelOctreeBakerKit.HistoryTimeline.self) != ObjectIdentifier(TerrainStudioKit.HistoryTimeline.self))
        let data = try VoxelOctreeBakerKit.Project().encoded()
        #expect(throws: (any Error).self) { try TerrainStudioKit.Project.read(data) }
    }
}
