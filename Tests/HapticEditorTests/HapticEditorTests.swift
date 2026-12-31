import AppKit
import HapticComposerKit
import SwiftUI
import Testing
@testable import HapticEditor

private let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../../Haptic Composer/Examples").standardizedFileURL

/// A window that is never shown.
@MainActor private final class Offscreen {
    let window: NSWindow
    convenience init(_ host: HapticEditorHost) { self.init(host.view) }
    init(_ view: AnyView) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: 1100, height: 700))
    }
    func settle(_ seconds: Double = 0.6) async {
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
}

@MainActor private func temporary(_ example: String) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gt-haptic-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent("Contacts.hapticrules")
    try FileManager.default.copyItem(at: examples.appendingPathComponent(example), to: file)
    return file
}

@MainActor private func edit(_ host: HapticEditorHost, _ undo: UndoManager, mass: Double) throws {
    let document = try #require(host.model.document)
    var next = document.project
    next["mass"] = mass
    document.change(next, undo: undo, name: "Set Mass")
    #expect(document.historyIssue == nil)
}

@Suite(.serialized) @MainActor struct HapticEditorTests {
    @Test func rendersEditsUndoesAndSaves() async throws {
        let file = try temporary("Sample.hapticrules")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let original = try Data(contentsOf: file)
        let undo = UndoManager()
        let host = try HapticEditorHost(url: file, undoManager: undo)
        var changes = 0
        host.onChange = { changes += 1 }
        let screen = Offscreen(host)
        await screen.settle()
        #expect(!host.isDirty)
        #expect(try host.takeSnapshot().encoded() == original)

        // The real editor drew something: many colors, not one flat fill.
        let picture = try screen.picture()
        var colors = Set<String>()
        for x in stride(from: 0, to: picture.pixelsWide, by: 7) {
            for y in stride(from: 0, to: picture.pixelsHigh, by: 7) {
                if let c = picture.colorAt(x: x, y: y) { colors.insert("\(c)") }
            }
        }
        #expect(colors.count > 20)
        try save(picture, "editor")

        host.model.document?.enableHistory()
        try edit(host, undo, mass: 1.5)
        try edit(host, undo, mass: 2)
        await screen.settle()
        #expect(changes > 0)
        #expect(host.isDirty)
        #expect(undo.undoActionName == "Set Mass")
        undo.undo()
        #expect(host.model.document?.project["mass"] == 1.5)
        #expect(undo.canRedo)

        let snapshot = try host.takeSnapshot(), data = try snapshot.encoded()
        try data.write(to: file, options: .atomic)
        try host.markSaved(snapshot)
        #expect(!host.isDirty)
        #expect(try Project.read(data)["mass"] == 1.5)
        var history = try HistoryTimeline(data: data, tool: Studio.cli)
        try history.verify()
        #expect(history.enrolled && history.steps.count == 2 && history.cursor == 1)
        #expect(history.steps.map(\.op) == ["Set Mass", "Set Mass"])
        try history.redo()
        #expect(try Project.read(history.current)["mass"] == 2)
        host.close()
        #expect(!undo.canUndo && !undo.canRedo)
        #expect(!screen.window.isVisible && !NSApp.isActive)
    }

    /// The fields used to turn the 0 of 0.7 into the smallest mass, 0.05, while the person was still typing.
    @Test func aNumberCanBeTypedKeyByKey() async throws {
        let file = try temporary("Sample.hapticrules")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let host = try HapticEditorHost(url: file, undoManager: UndoManager()), screen = Offscreen(host)
        await screen.settle()
        func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields) }
        func mass() -> Double? { host.model.document?.project["mass"] }
        let shown = try #require(mass()).formatted(.number.precision(.fractionLength(0...2)))
        let content = try #require(screen.window.contentView)
        let field = try #require(fields(content).first { $0.isEditable && $0.stringValue == shown })
        func type(_ text: String) async throws {
            #expect(screen.window.makeFirstResponder(field))
            await screen.settle(0.1)
            let editor = try #require(field.currentEditor() as? NSTextView)
            editor.selectAll(nil)
            for key in text { editor.insertText(String(key), replacementRange: editor.selectedRange()); await screen.settle(0.05) }
            editor.insertNewline(nil)
            await screen.settle(0.1)
        }
        try await type("0.7")
        #expect(mass() == 0.7 && field.stringValue == "0.7")
        try await type("0")
        #expect(mass() == 0.05 && field.stringValue == "0.05")
        try await type("99")
        #expect(mass() == 5)
        host.close()
    }

    @Test func opensTheToolsOwnHistory() async throws {
        let file = try temporary("History.hapticrules")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        // Written by the kit: one more recorded step.
        var kit = try HistoryTimeline(data: Data(contentsOf: file), tool: Studio.cli)
        var project = try Project.read(kit.current)
        project["gain"] = 0.5
        try kit.record(project.encoded(), op: "Written by the kit")
        let written = try kit.encoded()
        try written.write(to: file)

        let undo = UndoManager()
        let host = try HapticEditorHost(url: file, undoManager: undo)
        let screen = Offscreen(host)
        await screen.settle()
        #expect(!host.isDirty)
        #expect(try host.takeSnapshot().encoded() == written)
        #expect(undo.undoActionName == "Written by the kit")
        undo.undo()
        #expect(host.isDirty)
        #expect(host.model.document?.history?.cursor == kit.cursor - 1)
        try host.reload()
        #expect(!host.isDirty)
        #expect(undo.undoActionName == "Written by the kit")
        host.close()
    }

    @Test func badFilesChangeNothing() throws {
        let file = try temporary("Sample.hapticrules")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let undo = UndoManager()
        let host = try HapticEditorHost(url: file, undoManager: undo)
        try edit(host, undo, mass: 3)
        try Data("{}".utf8).write(to: file)
        #expect(throws: (any Error).self) { try host.reload() }
        #expect(host.model.document?.project["mass"] == 3)
        #expect(undo.canUndo)
        #expect(throws: (any Error).self) { try HapticEditorHost(url: file, undoManager: UndoManager()) }
    }

    /// The tool attaches the undo manager it reads from the environment. Nothing attaches it here beforehand.
    @Test func editorUsesTheFilesUndoManager() async throws {
        let model = HostModel(), undo = UndoManager()
        let data = try Data(contentsOf: examples.appendingPathComponent("History.hapticrules"))
        model.document = StudioDocument(example: try StudioDocumentSnapshot(data: data))
        let screen = Offscreen(AnyView(EditorRoot(model: model, undoManager: undo, requests: EditorRequests())))
        await screen.settle()
        #expect(undo.canUndo && undo.undoActionName == model.document?.history?.undoName)
        #expect(screen.window.undoManager !== undo)
    }

    @Test func editorFillsTheWindowToolbar() async throws {
        let file = try temporary("Sample.hapticrules")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let host = try HapticEditorHost(url: file, undoManager: UndoManager())
        let screen = Offscreen(host)
        await screen.settle()
        #expect((screen.window.toolbar?.items.count ?? 0) >= 4)
        host.close()
    }

    /// The app window has a sidebar too. SwiftUI's split view counts it twice when one sits inside the other.
    @Test func sidebarInsideTheAppsSidebarLeavesNoGap() async throws {
        final class Found { var frame = CGRect.zero }
        let found = Found()
        let view = SwiftUI.NavigationSplitView {
            List { Text(verbatim: "Project") }.navigationSplitViewColumnWidth(240)
        } detail: {
            HapticEditor.NavigationSplitView {
                List { Text(verbatim: "Workspaces") }
            } detail: {
                Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { found.frame = $0 }
            }
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: 1280, height: 800))
        window.layoutIfNeeded()
        defer { window.close() }
        for _ in 0..<100 where found.frame.width == 0 { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(300))   // the outer sidebar settles
        #expect(found.frame.maxX == 1280)
        #expect(found.frame.width > 700, "The content is \(found.frame.width) pt wide at 1280.")
    }

    @Test func shadersAndTextComeFromTheApp() throws {
        let view = MTKViewBox.make()
        try Renderer().prepare(view)
        #expect(Bundle.main.localizations.contains("en"))
        #expect(Bundle.main.localizations.count > 1)
    }

    @Test func workspaceBelongsToOneEditor() async throws {
        let file = try temporary("Sample.hapticrules")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let first = try HapticEditorHost(url: file, undoManager: UndoManager())
        let second = try HapticEditorHost(url: file, undoManager: UndoManager())
        let screens = [Offscreen(first), Offscreen(second)]
        for screen in screens { await screen.settle() }
        let before = try screens.map { try $0.picture().tiffRepresentation }
        first.workspace = 1
        first.workspace = 9
        for screen in screens { await screen.settle() }
        #expect(first.workspace == 1 && second.workspace == 2)
        #expect(try screens[0].picture().tiffRepresentation != before[0])
        #expect(try screens[1].picture().tiffRepresentation == before[1])
        try save(screens[0].picture(), "rules")

        // The tool's own notification must not reach a hidden tab.
        second.isActive = false
        await screens[1].settle()
        NotificationCenter.default.post(name: .studioWorkspace, object: 3)
        await screens[1].settle()
        #expect(second.workspace == 2)
        first.close(); second.close()
    }

    /// Hosting alone must not touch settings, the document controller, a controller or a game link.
    @Test func hostingHasNoSideEffects() async throws {
        let file = try temporary("Sample.hapticrules")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let before = try Data(contentsOf: file)
        let settings = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier!) ?? [:]
        let host = try HapticEditorHost(url: file, undoManager: UndoManager())
        let screen = Offscreen(host)
        for space in 0..<4 { host.workspace = space; await screen.settle() }
        #expect(!ControllerUse.busy)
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

private func save(_ picture: NSBitmapImageRep, _ name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["GT_PICTURE_DIR"] else { return }
    try picture.representation(using: .png, properties: [:])?
        .write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
}
