import AppKit
import GTCore
import HapticComposerKit
import MetalKit
import NeuralSkinStudioKit
import SwiftUI
import TerrainStudioKit
import Testing
import UniformTypeIdentifiers
@testable import HapticEditor
@testable import SkinEditor
@testable import SkinModule
@testable import TerrainEditor

private typealias Tool = NeuralSkinStudioKit.Engine
private typealias SkinProject = NeuralSkinStudioKit.Project
private typealias SkinHistory = NeuralSkinStudioKit.HistoryTimeline

private let tools = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardizedFileURL
private let examples = tools.appendingPathComponent("Neural Skin Studio/Examples")

/// A window that is never shown.
@MainActor private final class Offscreen {
    let window: NSWindow
    init(_ view: AnyView) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: 1100, height: 700))
    }
    func settle(_ seconds: Double = 0.8) async {
        window.contentView?.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .seconds(seconds))
        window.contentView?.layoutSubtreeIfNeeded()
    }
    func picture() throws -> NSBitmapImageRep {
        let view = try #require(window.contentView), bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }
    func colors() throws -> Int {
        let picture = try picture()
        var seen = Set<String>()
        for x in stride(from: 0, to: picture.pixelsWide, by: 7) {
            for y in stride(from: 0, to: picture.pixelsHigh, by: 7) { if let c = picture.colorAt(x: x, y: y) { seen.insert("\(c)") } }
        }
        return seen.count
    }
    /// The Metal view the editor made, which shows that its shaders loaded and its mesh arrived.
    var metalView: MTKView? {
        func find(_ view: NSView?) -> MTKView? { view.flatMap { v in v as? MTKView ?? v.subviews.lazy.compactMap { find($0) }.first } }
        return find(window.contentView)
    }
}

/// A temporary folder that goes away with the test.
private final class Desk: Sendable {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gt-skin-editor-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: folder) }

    func copy(_ source: URL, as name: String) throws -> URL {
        let file = folder.appendingPathComponent(name)
        try FileManager.default.copyItem(at: source, to: file)
        return file
    }
    /// The sample arm with settings that train in about a second. Another stiffness is another training.
    func arm(stiffness: Double) throws -> URL {
        var project = SkinProject()
        project["cell"] = 15; project["iterations"] = 1; project["stiffness"] = stiffness
        let file = folder.appendingPathComponent("Arm.nskinproject")
        try project.encoded().write(to: file)
        return file
    }
    /// What skin.train leaves in a project.
    func train(_ file: URL, _ input: JSONValue = [:]) async throws -> URL {
        let request = JobRequest(command: "skin.train", input: input, lane: .gpu, caller: .cli, sources: [], timeLimit: 60, diskEstimate: 0,
                                 resultName: "Trained \(UUID().uuidString)", resultKind: "skintraining", tool: "skin")
        return try await SkinModule.jobRunners[0].run(JobRun(request: request, sources: ["skin": file], output: folder, report: { _, _, _ in },
                                                             log: { _ in }, isStopping: { false })).file
    }
}

@MainActor private func edit(_ host: SkinEditorHost, _ undo: UndoManager, _ key: String, _ value: Double) throws {
    let document = try #require(host.model.document)
    var next = document.project
    next[key] = value
    document.change(next, undo: undo, name: "Set \(key)")
    #expect(document.historyIssue == nil)
}

/// Set GT_PICTURE_DIR to look at the pictures.
private func keep(_ picture: NSBitmapImageRep, _ name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["GT_PICTURE_DIR"] else { return }
    try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
}

@Suite(.serialized) @MainActor struct SkinEditorTests {
    @Test func rendersEditsUndoesAndSaves() async throws {
        let desk = try Desk(), file = try desk.copy(examples.appendingPathComponent("Sample.nskinproject"), as: "Arm.nskinproject")
        let original = try Data(contentsOf: file), undo = UndoManager()
        let host = try SkinEditorHost(url: file, undoManager: undo)
        var changes = 0
        host.onChange = { changes += 1 }
        let screen = Offscreen(host.view)
        await screen.settle(2)
        #expect(!host.isDirty)
        #expect(try host.takeSnapshot().encoded() == original)
        #expect(try screen.colors() > 20)
        #expect(screen.metalView?.device != nil && screen.metalView?.delegate is SkinEditor.Renderer)
        try keep(screen.picture(), "skin-editor")

        host.model.document?.enableHistory()
        try edit(host, undo, "bend", 50)
        try edit(host, undo, "bend", 60)
        await screen.settle()
        #expect(changes > 0 && host.isDirty && undo.undoActionName == "Set bend")
        undo.undo()
        #expect(host.model.document?.project["bend"] == 50 && undo.canRedo)

        let snapshot = try host.takeSnapshot(), data = try snapshot.encoded()
        try data.write(to: file, options: .atomic)
        try host.markSaved(snapshot)
        #expect(!host.isDirty)
        // The tool's library reads it, with the undo history.
        #expect(try SkinProject.read(data)["bend"] == 50)
        var history = try SkinHistory(data: data, tool: NeuralSkinStudioKit.Studio.cli)
        try history.verify()
        #expect(history.enrolled && history.steps.count == 2 && history.cursor == 1)
        try history.redo()
        #expect(try SkinProject.read(history.current)["bend"] == 60)
        host.close()
        #expect(!undo.canUndo && !undo.canRedo && !screen.window.isVisible && !NSApp.isActive)
    }

    @Test func opensTheToolsOwnHistoryAndKeepsBadFilesOut() async throws {
        let desk = try Desk(), file = try desk.copy(examples.appendingPathComponent("History.nskinproject"), as: "Old.nskinproject")
        var kit = try SkinHistory(data: Data(contentsOf: file), tool: NeuralSkinStudioKit.Studio.cli)
        var project = try SkinProject.read(kit.current)
        project["bend"] = 41
        try kit.record(project.encoded(), op: "Written by the kit")
        let written = try kit.encoded()
        try written.write(to: file)

        let undo = UndoManager(), host = try SkinEditorHost(url: file, undoManager: undo)
        let screen = Offscreen(host.view)
        await screen.settle()
        #expect(try !host.isDirty && host.takeSnapshot().encoded() == written)
        #expect(undo.undoActionName == "Written by the kit")
        undo.undo()
        #expect(host.isDirty)
        try host.reload()
        #expect(!host.isDirty && undo.undoActionName == "Written by the kit")

        try edit(host, undo, "bend", 25)
        try Data("{}".utf8).write(to: file)
        #expect(throws: (any Error).self) { try host.reload() }
        #expect(host.model.document?.project["bend"] == 25 && undo.canUndo)
        #expect(throws: (any Error).self) { try SkinEditorHost(url: file, undoManager: UndoManager()) }
        host.close()
    }

    /// The tool trains for its Preview workspace, Start Run, every export and two studies. Hosted, none of them may.
    @Test func nothingTrainsByItself() async throws {
        let desk = try Desk(), file = try desk.arm(stiffness: 21), project = try SkinProject.read(Data(contentsOf: file))
        let undo = UndoManager(), host = try SkinEditorHost(url: file, undoManager: undo)
        let document = try #require(host.model.document)
        let front = Offscreen(AnyView(SkinEditor.Editor(document: document).environment(\.appearsActive, true)))
        await front.settle()
        for page in SkinEditorHost.workspaces.indices {
            SkinEditorHost.showWorkspace(page)
            await front.settle(1.2)
            #expect(try front.colors() > 10)
            try keep(front.picture(), "skin-page-\(page)")
        }
        let shown = try SkinEditor.Engine.stage(project, page: 4, mode: 0, time: 0.2)
        #expect(shown.titles.contains("Reference solve") && !shown.titles.contains("Learned preview"))
        #expect(shown.captions.contains { !$0.isEmpty } && !shown.curves.isEmpty)
        let to = desk.folder.appendingPathComponent("No.nskinmodel")
        #expect(throws: (any Error).self) { try SkinEditor.Engine.train(project) { _, _, _ in } }
        #expect(throws: (any Error).self) { try SkinEditor.Engine.export(project, to: to) }
        for name in ["Model", "Elastic", "Morph", "Cloth"] { #expect(throws: (any Error).self) { try SkinEditor.Engine.exportChoice(project, name: name, to: to) } }
        #expect(throws: (any Error).self) { try SkinEditor.DentReleasePreview(project: project, handle: 0, depthMM: 10, drag: 0) }

        // Start Run changes nothing in the project. It asks the app once, when the app listens.
        let run = TrainingRun()
        run.train(document, undo: undo)
        #expect(!run.running && run.error?.contains("skin.train") == true)
        var asked = 0
        host.onTrainRequest = { asked += 1 }
        run.train(document, undo: undo)
        #expect(asked == 1 && !run.running && run.error != nil && !host.isDirty && !undo.canUndo)
        host.close()
        #expect(try FileManager.default.contentsOfDirectory(atPath: desk.folder.path) == ["Arm.nskinproject"])
    }

    @Test func showsAFinishedTrainingAndExportsIt() async throws {
        let desk = try Desk(), file = try desk.arm(stiffness: 22), undo = UndoManager()
        let host = try SkinEditorHost(url: file, undoManager: undo)
        let screen = Offscreen(host.view)
        await screen.settle()
        let trained = try await desk.train(file, ["elastic": true])
        host.trainings = [trained, desk.folder.appendingPathComponent("missing.nskintraining")]
        #expect(host.model.round == 1)
        let project = try #require(host.model.document?.project)
        #expect(allRuns(project).count == 1 && project.history.isEmpty && !host.isDirty)

        for (name, file) in [("Model", "Out.nskinmodel"), ("Morph", "Out.gltf"), ("Morph", "Two.glb"), ("GLB", "Out.glb"), ("Elastic", "Out")] {
            let ours = desk.folder.appendingPathComponent("ours-" + file), theirs = desk.folder.appendingPathComponent("theirs-" + file)
            try SkinEditor.Engine.exportChoice(project, name: name, to: ours)
            try Tool.exportChoice(project, name: name, to: theirs)
            #expect(FileManager.default.contentsEqual(atPath: ours.path, andPath: theirs.path), "\(file)")
        }
        #expect(throws: (any Error).self) { try SkinEditor.Engine.exportChoice(project, name: "Cloth", to: desk.folder.appendingPathComponent("cloth")) }
        #expect(throws: (any Error).self) { try SkinEditor.Engine.exportChoice(project, name: "GLB", to: desk.folder.appendingPathComponent("wrong.gltf")) }

        // A view setting keeps it. Another training setting does not.
        try edit(host, undo, "brushSize", 7)
        let viewed = try #require(host.model.document?.project)
        #expect(allRuns(viewed).count == 1)
        try edit(host, undo, "stiffness", 23)
        let other = try #require(host.model.document?.project)
        #expect(allRuns(other).isEmpty)
        #expect(throws: (any Error).self) { try SkinEditor.Engine.export(other, to: desk.folder.appendingPathComponent("No.nskinmodel")) }
        host.close()
        #expect(allRuns(project).isEmpty)
    }

    @Test func pointLoadsOnlyMeasure() throws {
        let failed = Result { try SkinEditor.PointLoadStudy(project: SkinProject(), vertex: -1) { _, _ in } }
        #expect(throws: (any Error).self) { try failed.get() }
    }

    /// One real frame: the tool's mesh, shaders and drawing code. The window pictures don't include Metal content.
    @Test func drawsAFrame() throws {
        let view = MTKView(frame: NSRect(x: 0, y: 0, width: 256, height: 256))
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.depthStencilPixelFormat = .depth32Float
        view.framebufferOnly = false
        view.autoResizeDrawable = false
        view.drawableSize = CGSize(width: 256, height: 256)
        let renderer = SkinEditor.Renderer()
        try renderer.prepare(view)
        renderer.upload(try SkinEditor.Engine.stage(SkinProject(), page: 0, mode: 0, time: 0).panes[0], to: view)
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

    @Test func runtimeFilesAndTextComeFromTheApp() throws {
        let ours = try #require(skinResources?.resourceURL).appendingPathComponent("Runtime"), theirs = tools.appendingPathComponent("Neural Skin Studio/Runtime")
        #expect(FileManager.default.contentsEqual(atPath: ours.path, andPath: theirs.path))
        #expect(Bundle.main.url(forResource: "Runtime", withExtension: nil) == nil)
        let japanese = try #require(Bundle.main.path(forResource: "ja", ofType: "lproj").flatMap { Bundle(path: $0) })
        #expect(japanese.localizedString(forKey: "Lattice", value: nil, table: nil) == "格子")
        #expect(japanese.localizedString(forKey: "The skin project to train", value: nil, table: nil).hasPrefix("学習"))
    }

    /// Hosting alone must not touch settings, files or a game link.
    @Test func hostingHasNoSideEffects() async throws {
        let desk = try Desk(), file = try desk.arm(stiffness: 24), before = try Data(contentsOf: file)
        let settings = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier!) ?? [:]
        let host = try SkinEditorHost(url: file, undoManager: UndoManager())
        let screen = Offscreen(host.view)
        await screen.settle(1.5)
        try host.markSaved(host.takeSnapshot())
        #expect(!host.isDirty)
        let after = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier!) ?? [:]
        #expect(Set(after.keys).subtracting(settings.keys).isEmpty, "\(after.keys)")
        host.close()
        #expect(try Data(contentsOf: file) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: desk.folder.path).count == 1)
    }

    // MARK: Three studios in one app

    @Test func threeEditorsWorkSideBySide() async throws {
        let desk = try Desk()
        let rules = try desk.copy(tools.appendingPathComponent("Haptic Composer/Examples/Sample.hapticrules"), as: "Contacts.hapticrules")
        let land = try desk.copy(tools.appendingPathComponent("Terrain Studio/Examples/Sample.terrainproject"), as: "Land.terrainproject")
        let arm = try desk.arm(stiffness: 25)
        let undos = (0..<3).map { _ in UndoManager() }
        let haptic = try HapticEditorHost(url: rules, undoManager: undos[0]), terrain = try TerrainEditorHost(url: land, undoManager: undos[1])
        let skin = try SkinEditorHost(url: arm, undoManager: undos[2])
        let screens = [Offscreen(haptic.view), Offscreen(terrain.view), Offscreen(skin.view)]
        for screen in screens { await screen.settle(1.5) }
        for screen in screens { #expect(try screen.colors() > 20) }
        #expect(screens[1].metalView?.delegate is TerrainEditor.Renderer && screens[2].metalView?.delegate is SkinEditor.Renderer)

        // An edit in one leaves the others alone.
        try edit(skin, undos[2], "bend", 45)
        #expect(skin.isDirty && !terrain.isDirty && !haptic.isDirty && undos.map(\.canUndo) == [false, false, true])
        for other in [rules, land] { #expect(throws: (any Error).self) { try SkinEditorHost(url: other, undoManager: UndoManager()) } }
        #expect(throws: (any Error).self) { try TerrainEditorHost(url: arm, undoManager: UndoManager()) }
        haptic.close(); terrain.close(); skin.close()
    }

    /// All three call their shaders sceneVertex and sceneFragment, with different layouts.
    @Test func eachEditorLoadsItsOwnShaders() throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), own = try #require(skinShaderLibrary(device))
        #expect(Set(own.functionNames) == ["sceneVertex", "sceneFragment"])
        let terrain = try #require(terrainShaderLibrary(device)), app = try #require(device.makeDefaultLibrary())
        #expect(terrain.functionNames.contains("reliefFragment") && app.functionNames.contains("sceneVertex"))
        func view() -> MTKView {
            let view = MTKView()
            view.colorPixelFormat = .bgra8Unorm_srgb
            view.depthStencilPixelFormat = .depth32Float
            return view
        }
        try SkinEditor.Renderer().prepare(view())
        try TerrainEditor.Renderer().prepare(view())
        try HapticEditor.Renderer().prepare(view())
    }

    /// Swift puts the module in every class name. A class that didn't would be defined twice.
    @Test func sharedCodeKeepsItsOwnIdentity() throws {
        var count: UInt32 = 0
        let path = try #require(Bundle.main.executablePath)
        let list = try #require(objc_copyClassNamesForImage(path, &count))
        defer { free(list) }
        let names = (0..<Int(count)).map { String(cString: list[$0]) }
        #expect(names.count > 10 && Set(names).count == names.count)
        #expect(Set([SkinEditor.Renderer.self, TerrainEditor.Renderer.self, HapticEditor.Renderer.self].map { NSStringFromClass($0) }).count == 3)
        #expect(Set([SkinEditor.StudioDocument.readableContentTypes, TerrainEditor.StudioDocument.readableContentTypes, HapticEditor.StudioDocument.readableContentTypes]).count == 3)
        #expect(SkinEditor.StudioDocument.readableContentTypes.first?.preferredFilenameExtension == "nskinproject")
        let data = try SkinProject().encoded()
        #expect(throws: (any Error).self) { try TerrainStudioKit.Project.read(data) }
        #expect(throws: (any Error).self) { try HapticComposerKit.Project.read(data) }
    }
}
