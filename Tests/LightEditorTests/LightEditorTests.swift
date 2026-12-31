import AppKit
import GTCore
import HapticComposerKit
import NeuralLightStudioKit
import SwiftUI
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import HapticEditor
@testable import LightEditor
@testable import LightModule

private typealias Tool = NeuralLightStudioKit.Engine
private typealias LightProject = NeuralLightStudioKit.Project
private typealias LightHistory = NeuralLightStudioKit.HistoryTimeline

private let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardizedFileURL
private let examples = folder.appendingPathComponent("Neural Light Studio/Examples")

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
}

/// A temporary folder that goes away with the test.
private final class Desk: Sendable {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gt-light-editor-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: folder) }

    func copy(_ path: String, as name: String) throws -> URL {
        let file = folder.appendingPathComponent(name)
        try FileManager.default.copyItem(at: path.hasPrefix("/") ? URL(fileURLWithPath: path) : examples.appendingPathComponent(path), to: file)
        return file
    }
    /// The built-in room with settings that bake in about a second. Another ray count is another bake.
    func room(rays: Double) throws -> URL {
        var project = LightProject()
        project["rays"] = rays; project["level"] = 2; project["epochs"] = 2
        let file = folder.appendingPathComponent("Room.nlightproject")
        try project.encoded().write(to: file)
        return file
    }
    /// What light.bake leaves in a project.
    func bake(_ file: URL, _ input: JSONValue = [:]) async throws -> URL {
        let request = JobRequest(command: "light.bake", input: input, lane: .gpu, caller: .cli, sources: [], timeLimit: 60, diskEstimate: 0,
                                 resultName: "Bake \(UUID().uuidString)", resultKind: "lightbake", tool: "light")
        return try await LightModule.jobRunners[0].run(JobRun(request: request, sources: ["light": file], output: folder, report: { _, _, _ in },
                                                              log: { _ in }, isStopping: { false })).file
    }
}

@MainActor private func edit(_ host: LightEditorHost, _ undo: UndoManager, _ key: String, _ value: Double) throws {
    let document = try #require(host.model.document)
    var next = document.project
    next[key] = value
    document.change(next, undo: undo, name: "Set \(key)")
    #expect(document.historyIssue == nil)
}

private func none(_: Int, _: Float) {}

@Suite(.serialized) @MainActor struct LightEditorTests {
    @Test func rendersEditsUndoesAndSaves() async throws {
        let desk = try Desk(), file = try desk.copy("Sample.nlightproject", as: "Room.nlightproject")
        let original = try Data(contentsOf: file), undo = UndoManager()
        let host = try LightEditorHost(url: file, undoManager: undo)
        var changes = 0
        host.onChange = { changes += 1 }
        let screen = Offscreen(host.view)
        await screen.settle()
        #expect(!host.isDirty)
        #expect(try host.takeSnapshot().encoded() == original)
        #expect(try screen.colors() > 20)

        host.model.document?.enableHistory()
        try edit(host, undo, "exposure", 0.5)
        try edit(host, undo, "exposure", 1)
        await screen.settle()
        #expect(changes > 0 && host.isDirty && undo.undoActionName == "Set exposure")
        undo.undo()
        #expect(host.model.document?.project["exposure"] == 0.5 && undo.canRedo)

        let snapshot = try host.takeSnapshot(), data = try snapshot.encoded()
        try data.write(to: file, options: .atomic)
        try host.markSaved(snapshot)
        #expect(!host.isDirty)
        // The tool's library reads it, with the undo history.
        #expect(try LightProject.read(data)["exposure"] == 0.5)
        var history = try LightHistory(data: data, tool: NeuralLightStudioKit.Studio.cli)
        try history.verify()
        #expect(history.enrolled && history.steps.count == 2 && history.cursor == 1)
        try history.redo()
        #expect(try LightProject.read(history.current)["exposure"] == 1)
        host.close()
        #expect(!undo.canUndo && !undo.canRedo && !screen.window.isVisible && !NSApp.isActive)
    }

    @Test func opensTheToolsOwnHistoryAndKeepsBadFilesOut() async throws {
        let desk = try Desk(), file = try desk.copy("History.nlightproject", as: "Old.nlightproject")
        var kit = try LightHistory(data: Data(contentsOf: file), tool: NeuralLightStudioKit.Studio.cli)
        var project = try LightProject.read(kit.current)
        project["exposure"] = 0.125
        try kit.record(project.encoded(), op: "Written by the kit")
        let written = try kit.encoded()
        try written.write(to: file)

        let undo = UndoManager(), host = try LightEditorHost(url: file, undoManager: undo)
        let screen = Offscreen(host.view)
        await screen.settle()
        #expect(try !host.isDirty && host.takeSnapshot().encoded() == written)
        #expect(undo.undoActionName == "Written by the kit")
        undo.undo()
        #expect(host.isDirty)
        try host.reload()
        #expect(!host.isDirty && undo.undoActionName == "Written by the kit")

        try edit(host, undo, "exposure", 0.25)
        try Data("{}".utf8).write(to: file)
        #expect(throws: (any Error).self) { try host.reload() }
        #expect(host.model.document?.project["exposure"] == 0.25 && undo.canUndo)
        #expect(throws: (any Error).self) { try LightEditorHost(url: file, undoManager: UndoManager()) }
        host.close()
    }

    /// The tool trains as soon as a file opens. Hosted, it must not, whatever the person clicks except through a job.
    @Test func nothingTrainsByItself() async throws {
        let desk = try Desk(), file = try desk.room(rays: 9), project = try LightProject.read(Data(contentsOf: file))
        let host = try LightEditorHost(url: file, undoManager: UndoManager())
        let screen = Offscreen(host.view)
        await screen.settle(2.5)
        #expect(BakeShelf.shared.isEmpty && LightEditorHost.opensOnTheScene)
        #expect(throws: (any Error).self) { try LightEditor.Engine.comparison(project, retrain: false, mark: false, progress: none) }
        #expect(throws: (any Error).self) { try LightEditor.Engine.export(project, to: desk.folder.appendingPathComponent("No.nlight")) }
        #expect(throws: (any Error).self) { try LightEditor.DoorBake(project) }
        #expect(throws: (any Error).self) { try LightEditor.GeometryBake(project) }

        // Start Run asks the app once, and only then.
        var asked = 0
        host.onBakeRequest = { asked += 1 }
        #expect(throws: (any Error).self) { try LightEditor.Engine.comparison(project, retrain: false, mark: false, progress: none) }
        await screen.settle(0.2)
        #expect(asked == 0)
        #expect(throws: (any Error).self) { try LightEditor.Engine.comparison(project, retrain: true, mark: false, progress: none) }
        await screen.settle(0.2)
        #expect(asked == 1)
        host.close()
        #expect(try FileManager.default.contentsOfDirectory(atPath: desk.folder.path) == ["Room.nlightproject"])

        // The tool's library keeps what it trained. It has nothing for this project, so nobody trained it.
        let epochs = Mutex(0)
        _ = try Tool.comparison(project, retrain: false, mark: false, render: false) { _, _ in epochs.withLock { $0 += 1 } }
        #expect(epochs.withLock { $0 } == 2)
    }

    @Test func showsAFinishedBakeAndExportsIt() async throws {
        let desk = try Desk(), file = try desk.room(rays: 10), undo = UndoManager()
        let host = try LightEditorHost(url: file, undoManager: undo)
        let screen = Offscreen(host.view)
        await screen.settle()
        let before = try screen.picture().tiffRepresentation
        let bake = try await desk.bake(file)
        host.bakes = [bake, desk.folder.appendingPathComponent("missing.nlightbake")]
        #expect(host.model.round == 1)
        await screen.settle(2)
        #expect(try screen.picture().tiffRepresentation != before)
        try save(screen.picture(), "light-editor")

        // Another gain needs no bake, and gives the tool's own numbers.
        try edit(host, undo, "lamp0", 2.5)
        let project = try #require(host.model.document?.project)
        let shown = try LightEditor.Engine.comparison(project, retrain: false, mark: true, progress: none)
        let tool = try Tool.comparison(project, retrain: false, mark: true, progress: none)
        #expect(shown.matches(project, mark: true, cpuReference: false, profileGPU: false) && !shown.matches(project, mark: false, cpuReference: false, profileGPU: false))
        #expect(shown.count == tool.count && shown.surfaces.map(\.vertices.count) == tool.surfaces.map(\.vertices.count))
        for (a, b) in zip(shown.results, tool.results) { #expect(abs((a.heldOut ?? -1) - (b.heldOut ?? -1)) < 1e-5, "\(a) \(b)") }
        #expect(throws: (any Error).self) { try LightEditor.Engine.comparison(project, retrain: false, mark: false, cpuReference: true, progress: none) }
        #expect(throws: (any Error).self) { try LightEditor.Engine.comparison(project, retrain: false, mark: false, profileGPU: true, progress: none) }

        // Save Field gives the tool's bytes. The report belongs to the baked gains only.
        let ours = desk.folder.appendingPathComponent("Ours.nlight"), theirs = desk.folder.appendingPathComponent("Theirs.nlight")
        try LightEditor.Engine.export(project, to: ours)
        try Tool.export(project, to: theirs)
        #expect(try Data(contentsOf: ours) == Data(contentsOf: theirs))
        #expect(throws: (any Error).self) { try shown.exportComparison(to: desk.folder.appendingPathComponent("Report")) }
        undo.undo()
        let first = try #require(host.model.document?.project)
        try LightEditor.Engine.comparison(first, retrain: false, mark: false, progress: none).exportComparison(to: desk.folder.appendingPathComponent("Report"))
        #expect(FileManager.default.fileExists(atPath: desk.folder.appendingPathComponent("Report/nlight_decoder.h").path))

        // Other training settings make the bake unusable.
        try edit(host, undo, "rays", 11)
        let other = try #require(host.model.document?.project)
        #expect(throws: (any Error).self) { try LightEditor.Engine.comparison(other, retrain: false, mark: false, progress: none) }
        host.close()
        #expect(throws: (any Error).self) { try LightEditor.Engine.comparison(first, retrain: false, mark: false, progress: none) }
    }

    @Test func workspacesOpenOnlyInTheActiveEditor() async throws {
        let desk = try Desk(), file = try desk.room(rays: 12)
        let document = LightEditor.StudioDocument(example: try LightEditor.StudioDocumentSnapshot(data: Data(contentsOf: file)))
        func screen(active: Bool) -> Offscreen { Offscreen(AnyView(LightEditor.Editor(document: document).environment(\.appearsActive, active))) }
        let front = screen(active: true), back = screen(active: false)
        await front.settle(); await back.settle()
        let before = try [front, back].map { try $0.picture().tiffRepresentation }
        for desk in LightEditorHost.workspaces.indices {
            LightEditorHost.showWorkspace(desk)
            await front.settle(desk == 1 ? 2 : 0.6)
            try save(front.picture(), "light-workspace-\(desk)")
        }
        #expect(try front.picture().tiffRepresentation != before[0])
        #expect(try back.picture().tiffRepresentation == before[1])
    }

    /// The app holds both studios. This host is linked with -all_load, so a doubled symbol would already have stopped the build.
    @Test func hapticAndLightRunInOneApp() async throws {
        let desk = try Desk()
        let rules = try desk.copy(folder.appendingPathComponent("Haptic Composer/Examples/Sample.hapticrules").path, as: "Contacts.hapticrules")
        let room = try desk.copy("Sample.nlightproject", as: "Room.nlightproject")
        let haptic = try HapticEditorHost(url: rules, undoManager: UndoManager()), light = try LightEditorHost(url: room, undoManager: UndoManager())
        let screens = [Offscreen(haptic.view), Offscreen(light.view)]
        for screen in screens { await screen.settle(); #expect(try screen.colors() > 20) }
        #expect(try haptic.takeSnapshot().encoded() == Data(contentsOf: rules))
        #expect(try light.takeSnapshot().encoded() == Data(contentsOf: room))
        try save(screens[0].picture(), "both-haptic"); try save(screens[1].picture(), "both-light")

        // Each draws with its own shaders. Only Light's have the comparison and inspection functions.
        try HapticEditor.Renderer().prepare(MTKViewBox.make())
        for (unlit, comparing) in [(false, false), (true, false), (false, true)] {
            try LightEditor.Renderer().prepare(MTKViewBox.make(), unlit: unlit, comparing: comparing)
        }
        let device = try #require(MTLCreateSystemDefaultDevice())
        #expect(device.makeDefaultLibrary()?.functionNames.contains("comparisonVertex") == false)
        #expect(lightShaderLibrary(device)?.functionNames.contains("comparisonVertex") == true)

        // Haptic's workspace command does not reach Light, and the names they register differ.
        #expect(HapticComposerKit.Studio.identifier != NeuralLightStudioKit.Studio.identifier && HapticComposerKit.Studio.cli != NeuralLightStudioKit.Studio.cli)
        for (id, end) in [("io.github.theisegoria.hapticcomposer.project", "hapticrules"), ("io.github.theisegoria.neurallightstudio.project", "nlightproject"),
                          ("io.github.theisegoria.lightreference", "lightreference")] {
            #expect(UTType(id)?.preferredFilenameExtension == end, "\(id)")
        }
        // Objective-C has one list of class names for the whole app.
        var count: UInt32 = 0
        let image = try #require(class_getImageName(LightEditorHost.self)), names = try #require(objc_copyClassNamesForImage(image, &count))
        let all = (0..<Int(count)).map { String(cString: names[$0]) }
        free(names)
        #expect(all.contains { $0.contains("HapticEditor") } && all.contains { $0.contains("LightEditor") } && Set(all).count == all.count)
        // Text of both, in Japanese too.
        let ja = try #require(Bundle.main.path(forResource: "ja", ofType: "lproj").flatMap(Bundle.init(path:)))
        #expect(ja.localizedString(forKey: "Start Run", value: nil, table: nil) == "学習開始")
        #expect(ja.localizedString(forKey: "This project has no finished bake. Make one with light.bake.", value: nil, table: nil).contains("ベイク"))
        haptic.close(); light.close()
    }

    /// Hosting alone must not touch settings, a game link or the folder.
    @Test func hostingHasNoSideEffects() async throws {
        let desk = try Desk(), file = try desk.room(rays: 12), before = try Data(contentsOf: file)
        let id = try #require(Bundle.main.bundleIdentifier), settings = UserDefaults.standard.persistentDomain(forName: id) ?? [:]
        let host = try LightEditorHost(url: file, undoManager: UndoManager())
        await Offscreen(host.view).settle()
        host.onSend = { Issue.record("Saving sent to a game.") }
        try host.markSaved(host.takeSnapshot())
        #expect(!host.isDirty)
        let after = UserDefaults.standard.persistentDomain(forName: id) ?? [:]
        #expect(Set(after.keys).subtracting(settings.keys).isEmpty, "\(after.keys)")
        host.close()
        #expect(try Data(contentsOf: file) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: desk.folder.path).count == 1)
    }

    @Test func examplesAndDecodersShipWithTheApp() throws {
        for name in ["Shutters", "Screen", "ScreenRig", "Gallery"] {
            let url = try #require(Bundle.main.url(forResource: name, withExtension: "nlightproject"))
            _ = try LightProject.read(Data(contentsOf: url))
        }
        let desk = try Desk()
        try Tool.exportDecoders(to: desk.folder.appendingPathComponent("Decoders"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: desk.folder.appendingPathComponent("Decoders").path).sorted() == ["nlight_decode.metal", "nlight_decoder.h"])
    }
}

/// Set GT_PICTURE_DIR to look at the pictures.
private func save(_ picture: NSBitmapImageRep, _ name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["GT_PICTURE_DIR"] else { return }
    try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
}
