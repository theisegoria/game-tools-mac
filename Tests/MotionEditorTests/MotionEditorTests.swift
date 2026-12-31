import AppKit
import HapticComposerKit
import MetalKit
import NeuralMotionStudioKit
import SwiftUI
import Synchronization
import TerrainStudioKit
import Testing
@testable import HapticEditor
@testable import MotionEditor
@testable import MotionModule
@testable import TerrainEditor

private typealias Tool = NeuralMotionStudioKit.Engine
private typealias MotionProject = NeuralMotionStudioKit.Project
private typealias MotionHistory = NeuralMotionStudioKit.HistoryTimeline

private let tools = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardizedFileURL
private let examples = tools.appendingPathComponent("Neural Motion Studio/Examples")

/// A window that is never shown.
@MainActor private final class Offscreen {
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

/// A temporary folder that goes away with the test.
private final class Desk: Sendable {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gt-motion-editor-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: folder) }
    func copy(_ path: URL, as name: String) throws -> URL {
        let file = folder.appendingPathComponent(name)
        try FileManager.default.copyItem(at: path, to: file)
        return file
    }
    func sample() throws -> URL { try copy(examples.appendingPathComponent("Sample.nmotionproject"), as: "Run.nmotionproject") }
}

@MainActor private func edit(_ host: MotionEditorHost, _ undo: UndoManager, speed: Double) throws {
    let document = try #require(host.model.document)
    var next = document.project
    next["speed"] = speed
    document.change(next, undo: undo, name: "Set Speed")
    #expect(document.historyIssue == nil)
}

@MainActor private func metalView() -> MTKView {
    let view = MTKView(frame: NSRect(x: 0, y: 0, width: 256, height: 256))
    view.isPaused = true
    view.enableSetNeedsDisplay = true
    view.colorPixelFormat = .bgra8Unorm_srgb
    view.depthStencilPixelFormat = .depth32Float
    view.framebufferOnly = false
    view.autoResizeDrawable = false
    view.drawableSize = CGSize(width: 256, height: 256)
    return view
}

@Suite(.serialized) @MainActor struct MotionEditorTests {
    @Test func rendersEditsUndoesAndSaves() async throws {
        let desk = try Desk(), file = try desk.sample(), original = try Data(contentsOf: file), undo = UndoManager()
        let host = try MotionEditorHost(url: file, undoManager: undo)
        var changes = 0
        host.onChange = { changes += 1 }
        let screen = Offscreen(host.view)
        await screen.settle(2)
        #expect(!host.isDirty)
        #expect(try host.takeSnapshot().encoded() == original)
        #expect(try screen.colors() > 20)
        #expect(screen.metalView?.device != nil && screen.metalView?.delegate is MotionEditor.Renderer)
        try save(screen, "motion-match")

        host.model.document?.enableHistory()
        try edit(host, undo, speed: 1.5)
        try edit(host, undo, speed: 2)
        await screen.settle()
        #expect(changes > 0 && host.isDirty)
        #expect(undo.undoActionName == "Set Speed")
        undo.undo()
        #expect(host.model.document?.project["speed"] == 1.5)
        #expect(undo.canRedo)

        let snapshot = try host.takeSnapshot(), data = try snapshot.encoded()
        try data.write(to: file, options: .atomic)
        try host.markSaved(snapshot)
        #expect(!host.isDirty)
        #expect(try MotionProject.read(data)["speed"] == 1.5)
        var history = try MotionHistory(data: data, tool: NeuralMotionStudioKit.Studio.cli)
        try history.verify()
        #expect(history.enrolled && history.steps.count == 2 && history.cursor == 1)
        try history.redo()
        #expect(try MotionProject.read(history.current)["speed"] == 2)
        host.close()
        #expect(!undo.canUndo && !undo.canRedo)
        #expect(!screen.window.isVisible && !NSApp.isActive)
    }

    @Test func everyPageShows() async throws {
        let desk = try Desk(), host = try MotionEditorHost(url: desk.sample(), undoManager: UndoManager()), screen = Offscreen(host.view)
        #expect(host.workspace == 2)
        for page in 0...4 {
            host.workspace = page
            await screen.settle(1.2)
            #expect(try screen.colors() > 15, "page \(page)")
            try save(screen, "motion-page\(page)")
        }
        host.workspace = 9
        #expect(host.workspace == 4 && !host.isDirty)
        host.close()
    }

    /// Real frames: the tool's meshes, mannequin, shaders and drawing code. The window pictures above don't include Metal content.
    @Test(arguments: [1, 2]) func drawsAFrame(_ page: Int) throws {
        let view = metalView(), renderer = MotionEditor.Renderer()
        try renderer.prepare(view)
        let frame = try MotionEditor.Engine.stage(MotionProject(), page: page, mode: 0, time: 0.25, session: MotionCache())
        let mesh = try #require(frame.panes.first)
        #expect(page != 1 || mesh.mannequin != nil, "the mannequin files are in the app")
        renderer.upload(mesh, to: view)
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
        let desk = try Desk(), file = try desk.copy(examples.appendingPathComponent("History.nmotionproject"), as: "Old.nmotionproject")
        var kit = try MotionHistory(data: Data(contentsOf: file), tool: NeuralMotionStudioKit.Studio.cli)
        var project = try MotionProject.read(kit.current)
        project["speed"] = 0.77
        try kit.record(project.encoded(), op: "Written by the kit")
        let written = try kit.encoded()
        try written.write(to: file)

        let undo = UndoManager(), host = try MotionEditorHost(url: file, undoManager: undo), screen = Offscreen(host.view)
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
        let desk = try Desk(), file = try desk.sample(), undo = UndoManager()
        let host = try MotionEditorHost(url: file, undoManager: undo)
        try edit(host, undo, speed: 2)
        try Data("{}".utf8).write(to: file)
        #expect(throws: (any Error).self) { try host.reload() }
        #expect(host.model.document?.project["speed"] == 2 && undo.canUndo)
        #expect(throws: (any Error).self) { try MotionEditorHost(url: file, undoManager: UndoManager()) }
        host.close()
    }

    /// Everything in the tool's editor that would train. The kit's own versions fit networks here.
    @Test func theEditorNeverTrains() async throws {
        let desk = try Desk(), file = try desk.sample()
        var learned = MotionProject()
        learned["learned"] = 1
        let session = MotionCache(), out = desk.folder.appendingPathComponent("out")
        for mode in [1, 2] { #expect(throws: (any Error).self) { try MotionEditor.Engine.stage(learned, page: 2, mode: mode, time: 0, session: session) } }
        #expect(throws: (any Error).self) { try MotionEditor.Engine.train(learned, session: session) { _, _, _ in Issue.record("it trained") } }
        #expect(throws: (any Error).self) { try MotionEditor.Engine.export(learned, to: out) }
        for name in ["Model", "Networks"] { #expect(throws: (any Error).self) { try MotionEditor.Engine.exportChoice(learned, name: name, to: out, session: session) } }
        #expect(throws: (any Error).self) { try MotionEditor.StanceSummary(conditioned: true) }
        #expect(!FileManager.default.fileExists(atPath: out.path))

        // Start Run asks the app and leaves the project as it was.
        let undo = UndoManager(), host = try MotionEditorHost(url: file, undoManager: undo), document = try #require(host.model.document), run = TrainingRun()
        run.train(document, undo: undo, preparedSource: nil)
        #expect(run.error?.contains("motion.train") == true && !run.running)
        var asked = 0
        host.onTrainingRequest = { asked += 1 }
        run.train(document, undo: undo, preparedSource: nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(asked == 1 && !run.running && run.error != nil && run.samples.isEmpty)
        #expect(document.project.history.isEmpty && !host.isDirty && !undo.canUndo)
        host.close()
    }

    /// The same bytes as the tool's own exports, from the calls behind the editor's Export page.
    @Test func exportsMatchTheToolsOwn() throws {
        let desk = try Desk()
        var project = MotionProject()
        project.cleanFeet = true
        for name in ["Model", "Database", "StanceGuide", "FootClock", "Biped"] {
            let ours = desk.folder.appendingPathComponent(name), theirs = desk.folder.appendingPathComponent(name + "-own")
            try MotionEditor.Engine.exportChoice(project, name: name, to: ours, session: MotionCache())
            try Tool.exportChoice(project, name: name, to: theirs, session: MotionCache())
            #expect(try Data(contentsOf: ours) == Data(contentsOf: theirs), "\(name)")
        }
        let runtime = desk.folder.appendingPathComponent("Runtime")
        try MotionEditor.Engine.copyRuntime(#require(Bundle.main.resourceURL).appendingPathComponent("Runtime"), to: runtime)
        let source = tools.appendingPathComponent("Neural Motion Studio/Runtime")
        #expect(try FileManager.default.contentsOfDirectory(atPath: runtime.path).sorted() == FileManager.default.contentsOfDirectory(atPath: source.path).sorted())
        #expect(MotionModule.runtimeFolder() != nil)
    }

    /// A record of a run, without training one.
    @Test func showsAFinishedRun() async throws {
        let desk = try Desk(), file = try desk.sample(), undo = UndoManager(), host = try MotionEditorHost(url: file, undoManager: undo)
        let fields: [String: Any] = ["id": UUID().uuidString, "number": 1, "started": 0, "settings": try MotionProject().trainingSnapshot().base64EncodedString(),
                                     "samples": [Any](), "report": ["score": 0.5], "state": "Completed", "fraction": 1]
        try JSONSerialization.data(withJSONObject: fields).write(to: desk.folder.appendingPathComponent("Record.json"))
        try host.add(run: desk.folder)
        #expect(host.model.document?.project.history.count == 1 && host.isDirty && undo.canUndo)
        try host.add(run: desk.folder)
        #expect(host.model.document?.project.history.count == 1)
        host.workspace = 3
        let screen = Offscreen(host.view)
        await screen.settle(1)
        try save(screen, "motion-run")
        undo.undo()
        #expect(!host.isDirty)
        host.close()
    }

    @Test func textComesFromTheApp() throws {
        let japanese = try #require(Bundle.main.path(forResource: "ja", ofType: "lproj").flatMap { Bundle(path: $0) })
        func text(_ key: String) -> String { japanese.localizedString(forKey: key, value: nil, table: nil) }
        #expect(text("Contacts (feet)") == "接地" && text("Fit (view)") == "全身表示")
        #expect(text("The motion project") == "モーションプロジェクト")
        #expect(text("This editor does not train. Use motion.train.").contains("motion.train"))
        #expect(text("Landforms…") == "地形を選択…")
        for command in MotionModule.commands {
            #expect(text(command.summary) != command.summary, "\(command.name)")
            for field in command.input.fields { #expect(text(field.summary) != field.summary, "\(command.name).\(field.name)") }
        }
    }

    /// Hosting alone must not touch settings, files or a game link.
    @Test func hostingHasNoSideEffects() async throws {
        let desk = try Desk(), file = try desk.sample(), before = try Data(contentsOf: file)
        let settings = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier!) ?? [:]
        let host = try MotionEditorHost(url: file, undoManager: UndoManager()), screen = Offscreen(host.view)
        await screen.settle(1.5)
        host.onSend = { Issue.record("Saving sent to a game.") }
        try host.markSaved(host.takeSnapshot())
        #expect(!host.isDirty)
        let after = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier!) ?? [:]
        #expect(Set(after.keys).subtracting(settings.keys).isEmpty, "\(after.keys)")
        host.close()
        #expect(try Data(contentsOf: file) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: desk.folder.path).count == 1)
    }
}

/// The app holds all three tools. They share type names, shader names and source files, so this looks for mix-ups.
@Suite(.serialized) @MainActor struct ThreeEditorsTests {
    @Test func threeEditorsWorkSideBySide() async throws {
        let desk = try Desk(), run = try desk.sample()
        let rules = try desk.copy(tools.appendingPathComponent("Haptic Composer/Examples/Sample.hapticrules"), as: "Contacts.hapticrules")
        let land = try desk.copy(tools.appendingPathComponent("Terrain Studio/Examples/Sample.terrainproject"), as: "Land.terrainproject")
        let undo = [UndoManager(), UndoManager(), UndoManager()]
        let haptic = try HapticEditorHost(url: rules, undoManager: undo[0]), terrain = try TerrainEditorHost(url: land, undoManager: undo[1])
        let motion = try MotionEditorHost(url: run, undoManager: undo[2])
        let screens = [Offscreen(haptic.view), Offscreen(terrain.view), Offscreen(motion.view)]
        for screen in screens { await screen.settle(1.5) }
        for screen in screens { #expect(try screen.colors() > 20) }
        #expect(screens[1].metalView?.delegate is TerrainEditor.Renderer && screens[2].metalView?.delegate is MotionEditor.Renderer)

        // An edit in one leaves the others alone.
        try edit(motion, undo[2], speed: 2)
        #expect(motion.isDirty && !haptic.isDirty && !terrain.isDirty && undo[2].canUndo && !undo[0].canUndo && !undo[1].canUndo)

        // None reads another's file.
        for other in [rules, land] { #expect(throws: (any Error).self) { try MotionEditorHost(url: other, undoManager: UndoManager()) } }
        #expect(throws: (any Error).self) { try HapticEditorHost(url: run, undoManager: UndoManager()) }
        #expect(throws: (any Error).self) { try TerrainEditorHost(url: run, undoManager: UndoManager()) }
        haptic.close(); terrain.close(); motion.close()
    }

    @Test func eachEditorLoadsItsOwnShaders() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let app = try #require(device.makeDefaultLibrary()), own = try #require(motionShaderLibrary(device)), terrain = try #require(terrainShaderLibrary(device))
        #expect(Set(own.functionNames).isSuperset(of: ["sceneVertex", "sceneFragment", "mannequinVertex", "mannequinFragment", "floorFragment"]))
        #expect(!app.functionNames.contains("mannequinVertex") && !terrain.functionNames.contains("mannequinVertex"))
        try MotionEditor.Renderer().prepare(metalView())
        try TerrainEditor.Renderer().prepare(metalView())
        try HapticEditor.Renderer().prepare(metalView())
    }

    /// Swift puts the module in every class name. A class that didn't would be defined twice.
    @Test func noClassIsDefinedTwice() throws {
        var count: UInt32 = 0
        let path = try #require(Bundle.main.executablePath), list = try #require(objc_copyClassNamesForImage(path, &count))
        defer { free(list) }
        let names = (0..<Int(count)).map { String(cString: list[$0]) }
        #expect(names.count > 15 && Set(names).count == names.count)
        #expect(Set([NSStringFromClass(MotionEditor.Renderer.self), NSStringFromClass(TerrainEditor.Renderer.self), NSStringFromClass(HapticEditor.Renderer.self)]).count == 3)
    }

    @Test func sharedCodeKeepsItsOwnIdentity() throws {
        #expect(MotionEditor.StudioDocument.readableContentTypes != TerrainEditor.StudioDocument.readableContentTypes)
        #expect(Set([NeuralMotionStudioKit.Studio.identifier, TerrainStudioKit.Studio.identifier, HapticComposerKit.Studio.identifier]).count == 3)
        let data = try MotionProject().encoded()
        #expect(throws: (any Error).self) { try TerrainStudioKit.Project.read(data) }
        #expect(throws: (any Error).self) { try HapticComposerKit.Project.read(data) }
    }
}

/// Set GT_PICTURE_DIR to look at the pictures.
@MainActor private func save(_ screen: Offscreen, _ name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["GT_PICTURE_DIR"] else { return }
    try screen.picture().representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
}
