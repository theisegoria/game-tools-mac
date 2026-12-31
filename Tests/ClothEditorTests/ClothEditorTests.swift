import AppKit
import GTCore
import HapticComposerKit
import MetalKit
import NeuralClothKit
import SwiftUI
import TerrainStudioKit
import Testing
@testable import ClothEditor
@testable import HapticEditor
@testable import TerrainEditor

private let tools = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardizedFileURL

/// A window that is never shown. `inApp` puts the editor beside a project sidebar, as the app's window does at 1280 × 800.
@MainActor private final class Offscreen {
    let window: NSWindow
    /// Where the app's tab row and the editor are, from the top left.
    @MainActor final class Places { var tabs = CGRect.zero, editor = CGRect.zero }
    let places = Places()
    init(_ view: AnyView, inApp: Bool = false) {
        let size = inApp ? CGSize(width: 1280, height: 800) : CGSize(width: 1100, height: 760)
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let places = places
        let content = inApp ? AnyView(SwiftUI.NavigationSplitView {
            List { Text(verbatim: "Project") }.navigationSplitViewColumnWidth(240)
        } detail: {
            VStack(spacing: 0) {
                Text(verbatim: "Tabs").frame(maxWidth: .infinity).frame(height: 34)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { places.tabs = $0 }
                view.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { places.editor = $0 }
            }
        }) : view
        window.contentView = NSHostingView(rootView: content.frame(width: size.width, height: size.height))
    }
    func settle(_ seconds: Double = 0.8) async {
        window.contentView?.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .seconds(seconds))
        window.contentView?.layoutSubtreeIfNeeded()
    }
    func picture() throws -> NSBitmapImageRep {
        let view = try #require(window.contentView?.superview ?? window.contentView)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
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
    func views<V: NSView>(_ type: V.Type) -> [V] {
        func find(_ view: NSView) -> [V] { (view as? V).map { [$0] } ?? [] + view.subviews.flatMap(find) }
        return window.contentView.map(find) ?? []
    }
    /// In the window, from the left.
    func frame(_ view: NSView) -> CGRect { view.convert(view.bounds, to: window.contentView) }
}

/// A temporary folder that goes away with the test.
private final class Desk: Sendable {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gt-cloth-editor-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: folder) }

    /// A small sleeve on an arm, as the tool saves it.
    func sleeve(_ name: String = "Sleeve", model: NeuralClothModel? = nil) throws -> URL {
        let url = folder.appendingPathComponent(name + ".nclothproject")
        try Self.project.save(to: url)
        try model?.encoded().write(to: url.appendingPathComponent("model.nclothmodel"))
        return url
    }
    static let project = DemoProject.make(segments: 16, rings: 12, seconds: 1)
    /// The tool's network before its first step, with the same labels as a trained one. Made on the CPU, without training.
    static func model(_ project: ClothProject = project) throws -> NeuralClothModel { try NeuralClothDryRun.run(project: project, batches: 1).model }
}

/// Every file with its content.
private func files(_ folder: URL) throws -> [String: Data] {
    var found: [String: Data] = [:]
    for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
        var isFolder: ObjCBool = false
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path, isDirectory: &isFolder)
        if !isFolder.boolValue { found[path] = try Data(contentsOf: folder.appendingPathComponent(path)) }
    }
    return found
}

/// As the app saves: into a new folder, which then takes the old one's place.
@MainActor private func save(_ host: ClothEditorHost) throws {
    let snapshot = try host.takeSnapshot(), new = host.url.deletingLastPathComponent().appendingPathComponent("New \(UUID().uuidString)")
    try ClothEditorHost.write(snapshot, to: new)
    try FileManager.default.removeItem(at: host.url)
    try FileManager.default.moveItem(at: new, to: host.url)
    try host.markSaved(snapshot)
}

@MainActor private func edit(_ host: ClothEditorHost, _ undo: UndoManager, _ name: String, _ change: (inout ClothProject) -> Void) throws {
    let studio = try #require(host.model.studio)
    step(undo) { studio.update(undo: undo, action: name, change) }
}

/// In the app one event is one step to undo. In a test's host such a step never ends by itself, not even with a plain undo manager.
@MainActor private func newUndo() -> UndoManager {
    let undo = UndoManager()
    undo.groupsByEvent = false
    return undo
}
@MainActor private func step(_ undo: UndoManager, _ body: () -> Void) {
    undo.beginUndoGrouping()
    body()
    undo.endUndoGrouping()
}

@MainActor private func wait(_ seconds: Double = 10, until done: () -> Bool) async {
    let end = Date().addingTimeInterval(seconds)
    while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
}

/// Set GT_PICTURE_DIR to look at the pictures.
private func keep(_ picture: NSBitmapImageRep, _ name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["GT_PICTURE_DIR"] else { return }
    try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
}

@Suite(.serialized) @MainActor struct ClothEditorTests {
    @Test func rendersEditsUndoesAndSaves() async throws {
        let desk = try Desk(), url = try desk.sleeve(), original = try files(url), undo = newUndo()
        let host = try ClothEditorHost(url: url, undoManager: undo)
        var changes = 0
        host.onChange = { changes += 1 }
        let screen = Offscreen(host.view)
        await screen.settle(2)
        #expect(!host.isDirty && changes == 0 && host.model.message == nil)
        #expect(try screen.colors() > 20)
        try keep(screen.picture(), "cloth-editor")

        try edit(host, undo, "First") { $0.training.batchSize = 5 }
        await screen.settle(0.2)
        try edit(host, undo, "Second") { $0.material.arealDensity = 0.5 }
        await screen.settle(0.2)
        #expect(changes >= 2 && host.isDirty && undo.undoActionName == "Second")
        #expect(host.model.studio?.current?.isEdited == true)
        undo.undo()
        #expect(host.isDirty && host.model.studio?.current?.project.training.batchSize == 5 && undo.canRedo)
        undo.undo()
        await screen.settle(0.2)
        #expect(!host.isDirty && host.model.studio?.current?.isEdited == false)
        undo.redo()
        #expect(host.isDirty)
        // Nothing was written so far.
        #expect(try files(url) == original)

        try save(host)
        #expect(!host.isDirty && undo.canUndo)
        let read = try ClothProject.load(from: url)
        #expect(read == host.model.studio?.current?.project && read.training.batchSize == 5)
        // The same files the tool writes.
        let theirs = desk.folder.appendingPathComponent("Theirs.nclothproject")
        try read.save(to: theirs)
        #expect(try files(url) == files(theirs))
        // Undo still works after saving, and the project is then unsaved again.
        undo.undo()
        #expect(host.isDirty)
        host.close()
        #expect(!undo.canUndo && !undo.canRedo && !screen.window.isVisible && !NSApp.isActive)
        #expect(try FileManager.default.contentsOfDirectory(atPath: desk.folder.path).sorted() == ["Sleeve.nclothproject", "Theirs.nclothproject"])
    }

    @Test func keepsTheModelAndFilesItDoesNotKnow() async throws {
        let desk = try Desk(), model = try Desk.model(), url = try desk.sleeve(model: model), undo = newUndo()
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Notes"), withIntermediateDirectories: true)
        try Data("fit".utf8).write(to: url.appendingPathComponent("Notes/fitting.txt"))
        let host = try ClothEditorHost(url: url, undoManager: undo), studio = try #require(host.model.studio)
        #expect(studio.current?.model == model && !host.isDirty)
        try edit(host, undo, "Pins") { $0.pinned = [1, 2, 3] }
        try save(host)
        #expect(try Data(contentsOf: url.appendingPathComponent("model.nclothmodel")) == model.encoded())
        #expect(try Data(contentsOf: url.appendingPathComponent("Notes/fitting.txt")) == Data("fit".utf8))
        #expect(try ClothProject.load(from: url).pinned == [1, 2, 3])

        // Another fabric needs another model. The tool keeps the old one in a file of its own, and undo brings it back, also after saving.
        try edit(host, undo, "Fabric") { $0.material.arealDensity = 0.5 }
        #expect(studio.current?.model == nil && host.isDirty)
        try save(host)
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathComponent("model.nclothmodel").path))
        #expect(try Data(contentsOf: url.appendingPathComponent("model.outdated.nclothmodel")) == model.encoded())
        // The same project opens with the outdated model, and that is no edit.
        let again = try ClothEditorHost(url: url, undoManager: UndoManager())
        #expect(again.model.studio?.current?.outdatedModel == model && !again.isDirty && studio.current?.outdatedModel == model)
        again.close()
        undo.undo()
        #expect(studio.current?.model == model && host.isDirty)
        try save(host)
        #expect(try Data(contentsOf: url.appendingPathComponent("model.nclothmodel")) == model.encoded())
        host.close()
    }

    /// The app's own store takes the folder, and notices when another program changes any file inside.
    @Test func savesThroughTheProjectStore() async throws {
        let desk = try Desk(), undo = newUndo(), model = try Desk.model()
        let store = try await ProjectStore.create(at: desk.folder.appendingPathComponent("Game", isDirectory: true))
        func stage(_ write: (URL) throws -> Void) async throws -> URL {
            let url = try await store.stagingFolder().appendingPathComponent("Sleeve.nclothproject")
            try write(url)
            return url
        }
        let made = try desk.sleeve(model: model)
        try Data("older".utf8).write(to: made.appendingPathComponent("model.replaced.nclothmodel"))
        let first = try await stage { try FileManager.default.copyItem(at: made, to: $0) }
        let asset = try await store.add(staged: first, name: "Sleeve", kind: "cloth", tool: "cloth", origin: nil, caller: .hand)
        let host = try ClothEditorHost(url: store.url(of: asset), undoManager: undo)
        try edit(host, undo, "Fabric") { $0.material.arealDensity = 0.5 }
        let snapshot = try host.takeSnapshot()
        // The store may ask for the same version twice, when another program wrote meanwhile.
        let once = try await stage { try ClothEditorHost.write(snapshot, to: $0) }, again = try await stage { try ClothEditorHost.write(snapshot, to: $0) }
        #expect(try files(once) == files(again))
        let saved = try await store.replace(asset.id, staged: again, origin: nil, caller: .hand)
        #expect(saved.sha256 != asset.sha256 && store.url(of: saved) == host.url)
        try host.markSaved(snapshot)
        #expect(!host.isDirty)
        // Every model file is still there.
        let models = try files(host.url).filter { $0.key.hasSuffix(".nclothmodel") }
        #expect(try models == ["model.outdated.nclothmodel": model.encoded(), "model.replaced.nclothmodel": Data("older".utf8)], "\(models.keys)")

        // Another program writes a model. The store refuses the next save, and nothing is overwritten.
        let theirs = Data("from another program".utf8), file = host.url.appendingPathComponent("model.nclothmodel")
        try theirs.write(to: file)
        undo.undo()
        #expect(host.isDirty && host.model.studio?.current?.model == model)
        let next = try host.takeSnapshot()
        let staged = try await stage { try ClothEditorHost.write(next, to: $0) }
        await #expect(throws: CommandError.self) { try await store.replace(asset.id, staged: staged, origin: nil, caller: .hand) }
        #expect(try Data(contentsOf: file) == theirs && host.isDirty)
        // The person keeps their own version. The other program's model moves aside.
        _ = try await store.acceptOutsideChange(asset.id, caller: .hand)
        _ = try await store.replace(asset.id, staged: staged, origin: nil, caller: .hand)
        try host.markSaved(next)
        let kept = try files(host.url).filter { $0.key.hasSuffix(".nclothmodel") }
        #expect(try kept["model.nclothmodel"] == model.encoded() && kept.values.contains(theirs) && kept.values.contains(Data("older".utf8)))
        #expect(kept.count == 4, "\(kept.keys)")
        host.close()
        await store.close()
    }

    /// The tool adds its newer inputs to such a model when it opens it, so the file and the model in memory differ.
    @Test func savesAnOlderModelOnce() throws {
        let desk = try Desk(), undo = newUndo()
        var older = try Desk.model()
        try #require(older.header.shapeSize == 0)
        (older.header.schema, older.header.rootFeatures, older.header.shapeJoints, older.header.shapeSpaceSHA256) = ("neural-cloth-model/2", nil, nil, nil)
        let data = try older.encoded(), url = try desk.sleeve(model: older), host = try ClothEditorHost(url: url, undoManager: undo)
        #expect(host.model.studio?.current?.model?.header.version == 3 && !host.isDirty && host.model.message != nil)
        try edit(host, undo, "Fabric") { $0.material.arealDensity = 0.5 }
        try save(host)
        try save(host)
        let models = try files(url).filter { $0.key.hasSuffix(".nclothmodel") }
        #expect(models == ["model.outdated.nclothmodel": data], "\(models.keys)")
        host.close()
    }

    /// Pins painted in the viewport and imported models use the project's undo too.
    @Test func everyEditCanBeUndone() async throws {
        let desk = try Desk(), undo = newUndo(), model = try Desk.model(), file = desk.folder.appendingPathComponent("Other.nclothmodel")
        try model.encoded().write(to: file)
        let host = try ClothEditorHost(url: try desk.sleeve(), undoManager: undo), studio = try #require(host.model.studio)
        #expect(!Desk.project.pinned.isEmpty)
        step(undo) { ViewportState().clearPins(studio) }
        #expect(studio.current?.project.pinned == [] && undo.canUndo && host.isDirty)
        undo.undo()
        #expect(studio.current?.project.pinned == Desk.project.pinned && !host.isDirty)
        step(undo) { studio.importModel(file) }
        #expect(studio.current?.model == model && host.isDirty && studio.errorMessage == nil)
        undo.undo()
        #expect(studio.current?.model == nil && !host.isDirty)
        host.close()
    }

    @Test func keepsAModelFileItCannotUse() throws {
        let desk = try Desk(), url = try desk.sleeve(), undo = newUndo(), file = url.appendingPathComponent("model.nclothmodel")
        try Data("not a model".utf8).write(to: file)
        let host = try ClothEditorHost(url: url, undoManager: undo)
        #expect(host.model.studio?.current?.model == nil && host.model.message != nil && !host.isDirty)
        try edit(host, undo, "Batch") { $0.training.batchSize = 5 }
        try save(host)
        try save(host)
        #expect(try Data(contentsOf: file) == Data("not a model".utf8))
        host.close()

        // A link could point outside the project, so it is refused instead of followed or lost.
        try FileManager.default.createSymbolicLink(at: url.appendingPathComponent("link"), withDestinationURL: desk.folder)
        let linked = try ClothEditorHost(url: url, undoManager: undo)
        #expect(throws: ClothFolder.Problem.self) { try linked.takeSnapshot().packed() }
        linked.close()
    }

    @Test func reloadsAndKeepsBadProjectsOut() async throws {
        let desk = try Desk(), url = try desk.sleeve(), undo = newUndo()
        let host = try ClothEditorHost(url: url, undoManager: undo)
        let screen = Offscreen(host.view)
        await screen.settle()
        try edit(host, undo, "Batch") { $0.training.batchSize = 5 }
        var other = Desk.project
        other.training.batchSize = 7
        try other.save(to: url)
        try host.reload()
        await screen.settle(0.3)
        #expect(!host.isDirty && host.model.studio?.current?.project.training.batchSize == 7 && !undo.canUndo)
        #expect(try screen.colors() > 20)

        try edit(host, undo, "Batch") { $0.training.batchSize = 9 }
        try Data("{}".utf8).write(to: url.appendingPathComponent("project.json"))
        #expect(throws: ClothFolder.Problem.self) { try host.reload() }
        #expect(host.model.studio?.current?.project.training.batchSize == 9 && undo.canUndo && host.isDirty)
        #expect(throws: ClothFolder.Problem.self) { try ClothEditorHost(url: url, undoManager: UndoManager()) }
        host.close()
    }

    /// Opening, looking and pressing every Train button only asks the app for a job.
    @Test func nothingTrainsByItself() async throws {
        let desk = try Desk(), url = try desk.sleeve(), before = try files(url), undo = newUndo()
        let host = try ClothEditorHost(url: url, undoManager: undo), studio = try #require(host.model.studio)
        let screen = Offscreen(host.view)
        await screen.settle(1.5)
        #expect(studio.jobs.isEmpty && !studio.isTraining && !host.isDirty)

        // The build rule put the check into the tool's queue.
        #expect(ClothEditor.changedToolFiles.count == 5)
        studio.startTraining()
        #expect(studio.jobs.isEmpty && !studio.isTraining && host.model.message?.contains("cloth.train") == true)
        var asked = 0
        host.onTrainRequest = { asked += 1 }
        // The toolbar's Train checks the garment first, then trains or shows what it found.
        studio.requestTraining()
        await wait { asked == 1 || studio.showGarmentCheck }
        if studio.showGarmentCheck { studio.showGarmentCheck = false; studio.startTraining() }
        #expect(asked == 1)
        studio.enqueue(studio.documents[0].id, overrides: .init(fabric: .denim))
        #expect(asked == 2 && studio.jobs.isEmpty && !studio.isTraining && !host.isDirty && !undo.canUndo)
        // Even the tool's own runner has no trainer here.
        #expect(throws: (any Error).self) {
            _ = try TrainingRunner.metal.run(Desk.project, desk.folder.appendingPathComponent("a.nclothcheckpoint"), nil, { _ in }, { true })
        }
        #expect(!FileManager.default.fileExists(atPath: studio.checkpointDirectory.path))
        host.close()
        #expect(try files(url) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: desk.folder.path) == ["Sleeve.nclothproject"])
    }

    @Test func offersAFinishedTraining() async throws {
        let desk = try Desk(), url = try desk.sleeve(), undo = newUndo(), model = try Desk.model()
        // What cloth.train leaves: a copy with a new name and the model. The first one was trained with other pins.
        var trained = Desk.project
        (trained.name, trained.pinned) = ("Sleeve trained", [1, 2, 3])
        let otherPins = desk.folder.appendingPathComponent("Other pins.nclothproject"), job = desk.folder.appendingPathComponent("Sleeve trained.nclothproject")
        try trained.save(to: otherPins)
        trained.pinned = Desk.project.pinned
        try trained.save(to: job)
        for folder in [otherPins, job] { try model.encoded().write(to: folder.appendingPathComponent("model.nclothmodel")) }
        let host = try ClothEditorHost(url: url, undoManager: undo), studio = try #require(host.model.studio)
        let screen = Offscreen(host.view)
        await screen.settle()
        host.trainings = [desk.folder.appendingPathComponent("missing"), url, otherPins]
        await screen.settle(1)
        #expect(host.model.finished == nil)
        host.trainings.append(job)
        await wait { host.model.finished != nil }
        // Only offered. The person decides, so opening a project never changes it.
        #expect(host.model.finished == model && studio.current?.model == nil && !host.isDirty)
        await screen.settle(0.3)
        try keep(screen.picture(), "cloth-finished")
        host.onTrainRequest = { Issue.record("There is a finished training already.") }
        studio.startTraining()
        #expect(host.model.message != nil)

        step(undo) { host.model.use() }
        #expect(studio.current?.model == model && host.isDirty && host.model.finished == nil && undo.canUndo && studio.showNeural)
        try save(host)
        #expect(try Data(contentsOf: url.appendingPathComponent("model.nclothmodel")) == model.encoded())
        await wait { studio.current?.evaluation != nil }
        #expect(studio.current?.evaluation != nil)
        await screen.settle(0.5)
        try keep(screen.picture(), "cloth-trained")
        undo.undo()
        #expect(studio.current?.model == nil && host.isDirty)
        undo.redo()
        #expect(studio.current?.model == model)

        // Pins and settings that training uses: one of them changed, and the training belongs to another project.
        try edit(host, undo, "Density") { $0.material.arealDensity = 0.5 }
        await screen.settle(0.6)
        #expect(host.model.finished == nil && studio.current?.model == nil)
        undo.undo()
        try host.reload()
        await screen.settle(0.6)
        #expect(host.model.finished == nil, "The project has this model already.")
        host.close()
    }

    /// The Metal picture that the window pictures don't include. It is the tool's own offscreen capture.
    @Test func drawsAFrame() async throws {
        let desk = try Desk(), host = try ClothEditorHost(url: try desk.sleeve(model: Desk.model()), undoManager: UndoManager())
        let studio = try #require(host.model.studio), file = desk.folder.appendingPathComponent("frame.png")
        try await ViewportCapture.savePNG(studio: studio, state: ViewportState(), to: file, width: 320, height: 200)
        let picture = try #require(NSBitmapImageRep(data: Data(contentsOf: file)))
        var seen = Set<String>()
        for x in stride(from: 0, to: 320, by: 4) { for y in stride(from: 0, to: 200, by: 4) { seen.insert("\(picture.colorAt(x: x, y: y)!)") } }
        #expect(seen.count > 60)
        try keep(picture, "cloth-frame")
        host.close()
    }

    /// The app's window at 1280 × 800 with its sidebar leaves about 850 to 1040 points for the editor.
    @Test func nothingIsSqueezedBesideTheSidebar() async throws {
        let desk = try Desk(), undo = newUndo()
        for (name, model) in [("Untrained", nil), ("Trained", try Desk.model())] {
            let host = try ClothEditorHost(url: try desk.sleeve(name, model: model), undoManager: undo), studio = try #require(host.model.studio)
            // The narrowest the editor can be without cutting anything off, with its inspector open.
            let alone = NSHostingView(rootView: host.view)
            alone.sizingOptions = [.minSize]
            #expect(alone.fittingSize.width <= 850, "\(name) needs \(alone.fittingSize.width) points.")

            let screen = Offscreen(host.view, inApp: true)
            if model != nil { await wait { studio.current?.evaluation != nil } }
            await screen.settle(1.5)
            try keep(screen.picture(), "cloth-app-\(name)")
            func inspector() throws -> CGRect { try #require(screen.views(NSScrollView.self).map(screen.frame).max { $0.minX < $1.minX }) }
            let calm = try inspector(), tabs = screen.places.tabs, editor = screen.places.editor
            #expect(calm.width >= 280 && calm.maxX <= 1281 && calm.minX > 700, "\(calm)")
            #expect(tabs.height == 34 && editor.width >= 850 && editor.height > 600, "\(tabs) \(editor)")
            // The same with both strips and a message in several lines. They take their room from the viewport.
            host.model.message = "A long message. " + String(repeating: "It goes on. ", count: 16)
            host.model.finished = try Desk.model()
            await screen.settle(0.5)
            try keep(screen.picture(), "cloth-app-\(name)-messages")
            #expect(screen.places.tabs == tabs && screen.places.editor == editor, "\(screen.places.tabs) \(screen.places.editor)")
            let busy = try inspector()
            #expect(busy.minY >= calm.minY + 40 && abs(busy.maxY - calm.maxY) <= 1 && busy.minX == calm.minX, "\(calm) \(busy)")
            host.close()
        }
    }

    @Test func textComesFromTheApp() throws {
        let japanese = try #require(Bundle.main.path(forResource: "ja", ofType: "lproj").flatMap { Bundle(path: $0) })
        func text(_ key: String) -> String { japanese.localizedString(forKey: key, value: "missing", table: nil) }
        #expect(text("Use This Model") == "このモデルを使う")
        for key in ["Skinned", "Import Model…", "Train Neural Cloth", "Problem", "Save with Command-S", "More"] { #expect(text(key) != "missing" && text(key) != key, "\(key)") }
    }

    /// Hosting alone must not touch settings or files, or make a sound.
    @Test func hostingHasNoSideEffects() async throws {
        let desk = try Desk(), url = try desk.sleeve(model: Desk.model()), before = try files(url)
        let settings = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier!) ?? [:]
        let host = try ClothEditorHost(url: url, undoManager: UndoManager()), studio = try #require(host.model.studio)
        let screen = Offscreen(host.view)
        await screen.settle(1.5)
        #expect(studio.sounds is SilentSounds && studio.queueStore == nil && studio.recents.isEmpty && studio.errorMessage == nil)
        // A hidden tab rests.
        host.isActive = false
        await screen.settle(0.3)
        let frame = studio.frame
        await screen.settle(0.5)
        #expect(studio.frame == frame)
        // The tool keeps this one in its settings.
        host.model.storage.values["NCSTrainingPanelExpanded"] = false
        try host.markSaved(host.takeSnapshot())
        let after = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier!) ?? [:]
        #expect(Set(after.keys).subtracting(settings.keys).isEmpty, "\(after.keys)")
        host.close()
        #expect(try files(url) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: desk.folder.path) == ["Sleeve.nclothproject"])
    }

    /// The tool keeps its training queue and checkpoints in the person's Library. This only looks at the folders' dates.
    @Test func leavesTheToolsOwnFoldersAlone() async throws {
        let folders = [TrainingQueueStore.defaultDirectory, StudioModel.defaultCheckpointDirectory]
        func state() -> [Date?] {
            folders.map { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
        }
        let before = state(), desk = try Desk(), host = try ClothEditorHost(url: try desk.sleeve(), undoManager: newUndo())
        let screen = Offscreen(host.view)
        await screen.settle()
        for _ in 0..<2 {
            let studio = try #require(host.model.studio)
            // No store: nothing is read at the start, locked, or written later. No names: nothing would be cleaned up.
            #expect(studio.queueStore == nil && studio.retiredCheckpoints.isEmpty && studio.jobs.isEmpty)
            #expect(studio.checkpointDirectory != StudioModel.defaultCheckpointDirectory)
            studio.startTraining()
            studio.pauseQueue()
            studio.resumeQueue()
            #expect(studio.jobs.isEmpty && !FileManager.default.fileExists(atPath: studio.checkpointDirectory.path))
            try host.reload()
        }
        host.close()
        await screen.settle(0.3)
        #expect(state() == before)
    }

    // MARK: Three studios in one app

    @Test func threeEditorsWorkSideBySide() async throws {
        let desk = try Desk(), undos = (0..<3).map { _ in UndoManager() }
        let rules = desk.folder.appendingPathComponent("Contacts.hapticrules"), land = desk.folder.appendingPathComponent("Land.terrainproject")
        try FileManager.default.copyItem(at: tools.appendingPathComponent("Haptic Composer/Examples/Sample.hapticrules"), to: rules)
        try FileManager.default.copyItem(at: tools.appendingPathComponent("Terrain Studio/Examples/Sample.terrainproject"), to: land)
        let sleeve = try desk.sleeve()
        let haptic = try HapticEditorHost(url: rules, undoManager: undos[0]), terrain = try TerrainEditorHost(url: land, undoManager: undos[1])
        let cloth = try ClothEditorHost(url: sleeve, undoManager: undos[2])
        let screens = [Offscreen(haptic.view), Offscreen(terrain.view), Offscreen(cloth.view)]
        for screen in screens { await screen.settle(1.5) }
        for screen in screens { #expect(try screen.colors() > 20) }
        #expect(screens[1].views(MTKView.self).first?.delegate is TerrainEditor.Renderer)

        // An edit in one leaves the others alone.
        try edit(cloth, undos[2], "Batch") { $0.training.batchSize = 5 }
        #expect(cloth.isDirty && !terrain.isDirty && !haptic.isDirty && undos.map(\.canUndo) == [false, false, true])
        for other in [rules, land] { #expect(throws: (any Error).self) { try ClothEditorHost(url: other, undoManager: UndoManager()) } }
        #expect(throws: (any Error).self) { try TerrainEditorHost(url: sleeve, undoManager: UndoManager()) }
        haptic.close(); terrain.close(); cloth.close()
    }

    /// Haptic's and Terrain's shaders have the same names in two libraries. The cloth tool has none: RealityKit draws it.
    @Test func eachEditorKeepsItsOwnShaders() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let terrain = try #require(terrainShaderLibrary(device)), app = try #require(device.makeDefaultLibrary())
        #expect(terrain.functionNames.contains("reliefFragment") && app.functionNames.contains("sceneVertex"))
        func view() -> MTKView {
            let view = MTKView()
            view.colorPixelFormat = .bgra8Unorm_srgb
            view.depthStencilPixelFormat = .depth32Float
            return view
        }
        try TerrainEditor.Renderer().prepare(view())
        try HapticEditor.Renderer().prepare(view())
        // A shader file, or a look into the app's own library, would need a bundle of its own as Terrain's have.
        let source = tools.appendingPathComponent("Neural Cloth Studio/Sources/NeuralClothStudio")
        for path in try FileManager.default.subpathsOfDirectory(atPath: source.path) {
            #expect(!path.hasSuffix(".metal"), "\(path)")
            if path.hasSuffix(".swift") {
                #expect(try !String(contentsOf: source.appendingPathComponent(path), encoding: .utf8).contains("makeDefaultLibrary"), "\(path)")
            }
        }
    }

    /// Swift puts the module in every class name. A class that didn't would be defined twice.
    @Test func sharedCodeKeepsItsOwnIdentity() throws {
        var count: UInt32 = 0
        let path = try #require(Bundle.main.executablePath)
        let list = try #require(objc_copyClassNamesForImage(path, &count))
        defer { free(list) }
        let names = (0..<Int(count)).map { String(cString: list[$0]) }
        #expect(names.count > 10 && Set(names).count == names.count)
        #expect(Set([NSStringFromClass(ClothEditor.HostModel.self), NSStringFromClass(TerrainEditor.HostModel.self), NSStringFromClass(HapticEditor.HostModel.self)]).count == 3)
        #expect(NSStringFromClass(ClothEditorHost.self) == "ClothEditor.ClothEditorHost")
    }
}
