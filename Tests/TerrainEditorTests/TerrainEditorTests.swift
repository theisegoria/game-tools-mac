import AppKit
import MetalKit
import SwiftUI
import TerrainStudioKit
import Testing
@testable import TerrainEditor

private let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../../Terrain Studio/Examples").standardizedFileURL

/// A window that is never shown.
@MainActor final class Offscreen {
    let window: NSWindow
    init(_ view: AnyView) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: 1100, height: 700))
    }
    func settle(_ seconds: Double = 0.8) async {
        window.contentView?.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .seconds(seconds))
        window.contentView?.layoutSubtreeIfNeeded()
    }
    func picture() throws -> NSBitmapImageRep {
        let view = try #require(window.contentView)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }
    func colors() throws -> Int {
        let picture = try picture()
        var colors = Set<String>()
        for x in stride(from: 0, to: picture.pixelsWide, by: 7) {
            for y in stride(from: 0, to: picture.pixelsHigh, by: 7) { if let c = picture.colorAt(x: x, y: y) { colors.insert("\(c)") } }
        }
        return colors.count
    }
    /// The Metal view the editor made, which shows that its shaders loaded and its mesh arrived.
    var metalView: MTKView? {
        func find(_ view: NSView?) -> MTKView? { view.flatMap { v in v as? MTKView ?? v.subviews.lazy.compactMap { find($0) }.first } }
        return find(window.contentView)
    }
}

@MainActor private func temporary(_ example: String) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gt-terrain-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent("Land.terrainproject")
    try FileManager.default.copyItem(at: examples.appendingPathComponent(example), to: file)
    return file
}

@MainActor private func edit(_ host: TerrainEditorHost, _ undo: UndoManager, rain: Double) throws {
    let document = try #require(host.model.document)
    var next = document.project
    next["rain"] = rain
    document.change(next, undo: undo, name: "Set Rain")
    #expect(document.historyIssue == nil)
}

func save(_ picture: NSBitmapImageRep, _ name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["GT_PICTURE_DIR"] else { return }
    try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
}

@Suite(.serialized) @MainActor struct TerrainEditorTests {
    @Test func rendersEditsUndoesAndSaves() async throws {
        let file = try temporary("Sample.terrainproject")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let original = try Data(contentsOf: file)
        let undo = UndoManager()
        let host = try TerrainEditorHost(url: file, undoManager: undo)
        var changes = 0
        host.onChange = { changes += 1 }
        let screen = Offscreen(host.view)
        await screen.settle(2)
        #expect(!host.isDirty)
        #expect(try host.takeSnapshot().encoded() == original)
        #expect(try screen.colors() > 20)
        #expect(screen.metalView?.device != nil && screen.metalView?.delegate is TerrainEditor.Renderer)
        try save(screen.picture(), "terrain")

        host.model.document?.enableHistory()
        try edit(host, undo, rain: 1.5)
        try edit(host, undo, rain: 2)
        await screen.settle()
        #expect(changes > 0 && host.isDirty)
        #expect(undo.undoActionName == "Set Rain")
        undo.undo()
        #expect(host.model.document?.project["rain"] == 1.5)
        #expect(undo.canRedo)

        let snapshot = try host.takeSnapshot(), data = try snapshot.encoded()
        try data.write(to: file, options: .atomic)
        try host.markSaved(snapshot)
        #expect(!host.isDirty)
        #expect(try Project.read(data)["rain"] == 1.5)
        var history = try HistoryTimeline(data: data, tool: Studio.cli)
        try history.verify()
        #expect(history.enrolled && history.steps.count == 2 && history.cursor == 1)
        try history.redo()
        #expect(try Project.read(history.current)["rain"] == 2)
        host.close()
        #expect(!undo.canUndo && !undo.canRedo)
        #expect(!screen.window.isVisible && !NSApp.isActive)
    }

    /// One real frame: the tool's mesh, shaders and drawing code. The rendered window pictures above don't include Metal content.
    @Test func drawsAFrame() throws {
        var project = Project()
        project["power"] = 6
        project.values["overlay.relief"] = 1   // uses the tool's third shader as well
        let view = MTKView(frame: NSRect(x: 0, y: 0, width: 256, height: 256))
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.depthStencilPixelFormat = .depth32Float
        view.framebufferOnly = false
        view.autoResizeDrawable = false
        view.drawableSize = CGSize(width: 256, height: 256)
        let renderer = Renderer()
        try renderer.prepare(view)
        renderer.upload(try TerrainEditor.Engine.preview(project, mode: 0, time: 0.25).mesh, to: view)
        let texture = try #require(view.currentDrawable?.texture)
        renderer.draw(in: view)
        var pixels = [UInt32](repeating: 0, count: 256 * 256)
        let end = Date().addingTimeInterval(5)
        repeat {   // the tool doesn't hand out its command buffer
            Thread.sleep(forTimeInterval: 0.05)
            pixels.withUnsafeMutableBytes { texture.getBytes($0.baseAddress!, bytesPerRow: 1024, from: MTLRegionMake2D(0, 0, 256, 256), mipmapLevel: 0) }
        } while Set(pixels).count < 100 && Date() < end
        #expect(Set(pixels).count > 100)
    }

    @Test func opensTheToolsOwnHistory() async throws {
        let file = try temporary("History.terrainproject")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        // Written by the kit: one more recorded step.
        var kit = try HistoryTimeline(data: Data(contentsOf: file), tool: Studio.cli)
        var project = try Project.read(kit.current)
        project["talus"] = 0.77
        try kit.record(project.encoded(), op: "Written by the kit")
        let written = try kit.encoded()
        try written.write(to: file)

        let undo = UndoManager()
        let host = try TerrainEditorHost(url: file, undoManager: undo)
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
        let file = try temporary("Sample.terrainproject")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let undo = UndoManager()
        let host = try TerrainEditorHost(url: file, undoManager: undo)
        try edit(host, undo, rain: 3)
        try Data("{}".utf8).write(to: file)
        #expect(throws: (any Error).self) { try host.reload() }
        #expect(host.model.document?.project["rain"] == 3 && undo.canUndo)
        #expect(throws: (any Error).self) { try TerrainEditorHost(url: file, undoManager: UndoManager()) }
    }

    @Test(arguments: ["Glade", "Water/StillPool", "Landforms/Canyon"]) func examplesRender(_ name: String) async throws {
        let file = try temporary(name + ".terrainproject")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let host = try TerrainEditorHost(url: file, undoManager: UndoManager())
        let screen = Offscreen(host.view)
        await screen.settle(2)
        #expect(screen.metalView != nil)
        #expect(!host.isDirty)
        host.close()
    }

    /// The tool's preview would train the U-Net on the GPU. Asking for it here gives the solver's preview.
    @Test func theEditorNeverTrains() throws {
        var project = Project()
        project["power"] = 6
        #expect(TerrainStudioKit.Engine.supportsNeuralPreview(project))
        #expect(!TerrainEditor.Engine.supportsNeuralPreview(project))
        var cache = TerrainPreviewCache()
        for asked in [try TerrainEditor.Engine.preview(project, mode: 4, time: 0.25), try TerrainEditor.Engine.preview(project, mode: 4, time: 0.25, cache: &cache)] {
            #expect(asked.metrics.first?.0 == "Preview")   // the tool says "U-Net" when it used one
        }
        #expect(NSLocalizedString("U-Net preview", comment: "").contains("Terrain Studio"))
    }

    @Test func examplesAndTextComeFromTheApp() throws {
        for name in ["ThreeCaves", "Caves"] { #expect(Bundle.main.url(forResource: name, withExtension: "json") != nil) }
        let japanese = try #require(Bundle.main.path(forResource: "ja", ofType: "lproj").flatMap { Bundle(path: $0) })
        #expect(japanese.localizedString(forKey: "Landforms…", value: nil, table: nil) == "地形を選択…")
        #expect(japanese.localizedString(forKey: "Make a small picture of a landscape from above", value: nil, table: nil).hasPrefix("地形"))
    }

    /// Hosting alone must not touch settings, files or a game link.
    @Test func hostingHasNoSideEffects() async throws {
        let file = try temporary("Sample.terrainproject")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let before = try Data(contentsOf: file)
        let settings = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier!) ?? [:]
        let host = try TerrainEditorHost(url: file, undoManager: UndoManager())
        let screen = Offscreen(host.view)
        await screen.settle(1.5)
        #expect((screen.window.toolbar?.items.count ?? 0) >= 4)
        host.onSend = { Issue.record("Saving sent to a game.") }
        try host.markSaved(host.takeSnapshot())
        #expect(!host.isDirty)
        let after = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier!) ?? [:]
        #expect(Set(after.keys).subtracting(settings.keys).isEmpty, "\(after.keys)")
        host.close()
        #expect(try Data(contentsOf: file) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path).count == 1)
    }
}
