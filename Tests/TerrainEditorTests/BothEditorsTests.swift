import AppKit
import HapticComposerKit
import MetalKit
import SwiftUI
import TerrainStudioKit
import Testing
@testable import HapticEditor
@testable import TerrainEditor

private let tools = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardizedFileURL

/// The app holds both tools. They share type names, shader names and source files, so this looks for mix-ups.
@Suite(.serialized) @MainActor struct BothEditorsTests {
    @Test func bothEditorsWorkSideBySide() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gt-both-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rules = folder.appendingPathComponent("Contacts.hapticrules"), land = folder.appendingPathComponent("Land.terrainproject")
        try FileManager.default.copyItem(at: tools.appendingPathComponent("Haptic Composer/Examples/Sample.hapticrules"), to: rules)
        try FileManager.default.copyItem(at: tools.appendingPathComponent("Terrain Studio/Examples/Sample.terrainproject"), to: land)

        let hapticUndo = UndoManager(), terrainUndo = UndoManager()
        let haptic = try HapticEditorHost(url: rules, undoManager: hapticUndo)
        let terrain = try TerrainEditorHost(url: land, undoManager: terrainUndo)
        let screens = [Offscreen(haptic.view), Offscreen(terrain.view)]
        for screen in screens { await screen.settle(1.5) }
        for screen in screens { #expect(try screen.colors() > 20) }
        #expect(screens[1].metalView?.delegate is TerrainEditor.Renderer)

        // An edit in one leaves the other alone.
        let document = try #require(terrain.model.document)
        var next = document.project
        next["rain"] = 2
        document.change(next, undo: terrainUndo, name: "Set Rain")
        #expect(terrain.isDirty && !haptic.isDirty && terrainUndo.canUndo && !hapticUndo.canUndo)

        // Neither reads the other's file.
        #expect(throws: (any Error).self) { try TerrainEditorHost(url: rules, undoManager: UndoManager()) }
        #expect(throws: (any Error).self) { try HapticEditorHost(url: land, undoManager: UndoManager()) }
        haptic.close(); terrain.close()
    }

    /// Both tools call their shaders sceneVertex and sceneFragment, with different layouts.
    @Test func eachEditorLoadsItsOwnShaders() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let app = try #require(device.makeDefaultLibrary()), own = try #require(terrainShaderLibrary(device))
        #expect(!app.functionNames.contains("reliefFragment"))
        #expect(Set(own.functionNames) == ["sceneVertex", "sceneFragment", "reliefFragment"])
        func view() -> MTKView {
            let view = MTKView()
            view.colorPixelFormat = .bgra8Unorm_srgb
            view.depthStencilPixelFormat = .depth32Float
            return view
        }
        // Only Terrain's own shaders have reliefFragment. The tool makes this pipeline when its library has it, and stays silent when not.
        let renderer = TerrainEditor.Renderer()
        try renderer.prepare(view())
        let relief = Mirror(reflecting: renderer).children.first { $0.label == "reliefPipeline" }?.value as? any MTLRenderPipelineState
        #expect(relief != nil, "Viewport.swift loads the app's default shaders. Its build rule in targets/terrain.yml did not run.")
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
        #expect(NSStringFromClass(TerrainEditor.Renderer.self) != NSStringFromClass(HapticEditor.Renderer.self))
    }

    /// The live link and the history are the same source in both tools, but their identities must differ.
    @Test func sharedCodeKeepsItsOwnIdentity() throws {
        #expect(TerrainEditor.StudioDocument.readableContentTypes != HapticEditor.StudioDocument.readableContentTypes)
        #expect(Notification.Name("\(TerrainStudioKit.Studio.identifier).workspace") != Notification.Name("\(HapticComposerKit.Studio.identifier).workspace"))
        #expect(ObjectIdentifier(TerrainStudioKit.HistoryTimeline.self) != ObjectIdentifier(HapticComposerKit.HistoryTimeline.self))
        let data = try TerrainStudioKit.Project().encoded()
        #expect(throws: (any Error).self) { try HapticComposerKit.Project.read(data) }
        #expect(try TerrainStudioKit.HistoryTimeline(data: data, tool: TerrainStudioKit.Studio.cli).current == data)
    }
}
