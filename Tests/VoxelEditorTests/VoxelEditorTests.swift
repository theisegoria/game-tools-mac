import AppKit
import MetalKit
import SwiftUI
import Testing
import VoxelOctreeBakerKit
@testable import VoxelEditor

private let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../../Voxel Octree Baker/Examples").standardizedFileURL

@MainActor private func folder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gt-voxel-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

@MainActor private func temporary(_ example: String) throws -> URL {
    let file = try folder().appendingPathComponent("Arch.svoproject")
    try FileManager.default.copyItem(at: examples.appendingPathComponent(example), to: file)
    return file
}

/// The tool's cube with big cells, so that the editor's own preview bake is short.
@MainActor private func cube() throws -> URL {
    var project = try VoxelOctreeBakerKit.Engine.importing(examples.appendingPathComponent("Cube.obj"), into: Project())
    project["cell"] = 25
    let file = try folder().appendingPathComponent("Cube.svoproject")
    try project.encoded().write(to: file)
    return file
}

@MainActor private func edit(_ host: VoxelEditorHost, _ undo: UndoManager, cell: Double) throws {
    let document = try #require(host.model.document)
    var next = document.project
    next["cell"] = cell
    document.change(next, undo: undo, name: "Set Cell")
    #expect(document.historyIssue == nil)
}

@Suite(.serialized) @MainActor struct VoxelEditorTests {
    @Test func rendersEditsUndoesAndSaves() async throws {
        let file = try cube()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let original = try Data(contentsOf: file)
        let undo = UndoManager()
        let host = try VoxelEditorHost(url: file, undoManager: undo)
        var changes = 0
        host.onChange = { changes += 1 }
        let screen = Offscreen(host.view)
        await screen.settle(2)
        #expect(!host.isDirty)
        #expect(try host.takeSnapshot().encoded() == original)
        #expect(try screen.colors() > 20)
        // The octree view: the preview was baked and handed to the tool's ray caster.
        #expect(screen.metalView?.device != nil)
        #expect((screen.metalView?.delegate as? RayRenderer)?.mapping != nil)
        try save(screen.picture(), "voxel-editor")

        host.model.document?.enableHistory()
        try edit(host, undo, cell: 30)
        try edit(host, undo, cell: 35)
        await screen.settle()
        #expect(changes > 0 && host.isDirty)
        #expect(undo.undoActionName == "Set Cell")
        undo.undo()
        #expect(host.model.document?.project["cell"] == 30)
        #expect(undo.canRedo)

        let snapshot = try host.takeSnapshot(), data = try snapshot.encoded()
        try data.write(to: file, options: .atomic)
        try host.markSaved(snapshot)
        #expect(!host.isDirty)
        #expect(try Project.read(data)["cell"] == 30)
        var history = try HistoryTimeline(data: data, tool: Studio.cli)
        try history.verify()
        #expect(history.enrolled && history.steps.count == 2 && history.cursor == 1)
        try history.redo()
        #expect(try Project.read(history.current)["cell"] == 35)
        host.close()
        #expect(!undo.canUndo && !undo.canRedo)
        #expect(!screen.window.isVisible && !NSApp.isActive)
    }

    /// Real frames from the tool's ray caster and from its cutaway pipeline. The window pictures don't include Metal content.
    @Test func drawsFrames() throws {
        let file = try cube()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        #expect(try RayRenderer.verifySample(Project.read(Data(contentsOf: file))) > 500)
        // The ruler's shader. Like the ray caster's, it is only in the tool's own bundle.
        #expect(try SurfaceSampler(device: #require(MTLCreateSystemDefaultDevice())) != nil)
        let view = MTKView()
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.depthStencilPixelFormat = .depth32Float
        try VoxelEditor.Renderer().prepare(view)
    }

    @Test func opensTheToolsOwnHistory() async throws {
        let file = try temporary("History.svoproject")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        // Written by the kit: one more recorded step.
        var kit = try HistoryTimeline(data: Data(contentsOf: file), tool: Studio.cli)
        var project = try Project.read(kit.current)
        project["cell"] = 33
        try kit.record(project.encoded(), op: "Written by the kit")
        let written = try kit.encoded()
        try written.write(to: file)

        let undo = UndoManager()
        let host = try VoxelEditorHost(url: file, undoManager: undo)
        let screen = Offscreen(host.view)
        await screen.settle()
        #expect(!host.isDirty)
        #expect(try host.takeSnapshot().encoded() == written)
        #expect(undo.undoActionName == "Written by the kit")
        undo.undo()
        #expect(host.isDirty && host.model.document?.history?.cursor == kit.cursor - 1)
        try host.reload()
        #expect(!host.isDirty && undo.undoActionName == "Written by the kit")
        host.close()
    }

    @Test func badFilesChangeNothing() throws {
        let file = try cube()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let undo = UndoManager()
        let host = try VoxelEditorHost(url: file, undoManager: undo)
        try edit(host, undo, cell: 40)
        try Data("{}".utf8).write(to: file)
        #expect(throws: (any Error).self) { try host.reload() }
        #expect(host.model.document?.project["cell"] == 40 && undo.canUndo)
        #expect(throws: (any Error).self) { try VoxelEditorHost(url: file, undoManager: UndoManager()) }
    }

    @Test func textComesFromTheApp() throws {
        let japanese = try #require(Bundle.main.path(forResource: "ja", ofType: "lproj").flatMap { Bundle(path: $0) })
        let english = try #require(Bundle.main.path(forResource: "en", ofType: "lproj").flatMap { Bundle(path: $0) })
        func text(_ key: String, _ bundle: Bundle) -> String { bundle.localizedString(forKey: key, value: "missing", table: nil) }
        // The three words that mean something else in Terrain Studio.
        for (key, en, ja) in [("Level (octree)", "Level", "レベル"), ("Measure (ruler)", "Measure", "計測"), ("Water (map)", "Water", "水"), ("Source (terrain)", "Source", "元の地形")] {
            #expect(text(key, english) == en && text(key, japanese) == ja)
        }
        #expect(text("Level", japanese) == "平均と同じ")
        #expect(text("Shaded", japanese) != "missing")
        #expect(text("Bake a project into a .svo octree. A project set to use Metal waits for approval", japanese).hasPrefix("プロジェクト"))
    }

    /// Hosting alone must not touch settings or files.
    @Test func hostingHasNoSideEffects() async throws {
        let file = try cube()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let before = try Data(contentsOf: file)
        let settings = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier!) ?? [:]
        let host = try VoxelEditorHost(url: file, undoManager: UndoManager())
        let screen = Offscreen(host.view)
        await screen.settle(1.5)
        #expect((screen.window.toolbar?.items.count ?? 0) >= 3)
        try host.markSaved(host.takeSnapshot())
        #expect(!host.isDirty)
        let after = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier!) ?? [:]
        #expect(Set(after.keys).subtracting(settings.keys).isEmpty, "\(after.keys)")
        host.close()
        #expect(try Data(contentsOf: file) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path).count == 1)
    }
}
