import AppKit
import SwiftUI
import StudioKit

/// Neural Light Studio's own editor for one `.nlightproject` file, without a document window.
/// It never writes the file. Take a snapshot, write it with `write(_:to:)`, then call `markSaved(_:as:)`.
/// It never trains either: give it the finished `light.bake` folders in `bakes`.
@MainActor public final class LightEditorHost: HostedEditor {
    public let requests = EditorRequests()
    /// Called on the main actor after the project or its history changes.
    public var onChange: (() -> Void)?
    public private(set) var url: URL
    /// Set to false while the editor's tab is hidden. It then ignores its shortcuts.
    public var isActive: Bool {
        get { model.isActive }
        set {
            model.isActive = newValue
            if newValue { EditorRequests.front = requests }
        }
    }

    /// Finished `light.bake` folders. The editor shows one that fits the open project. Set it again when a job ends.
    public var bakes: [URL] = [] {
        // The app sets this only while no sheet is open: a new round drops what is typed there.
        didSet {
            let before = model.document.map { BakeShelf.shared.bake(for: $0.project) != nil } ?? false
            // A folder that can't be read is left out, as if it were not there.
            BakeShelf.shared.set(bakes.compactMap { try? LightBake($0) }, for: id)
            if !before, let document = model.document, BakeShelf.shared.bake(for: document.project) != nil { model.round += 1 }
        }
    }
    /// The person pressed Start Run and no bake fits. Save the file, then run `light.bake`. Without this the editor names the command.
    public var onBakeRequest: (() -> Void)? {
        didSet { BakeShelf.shared.setCanAsk(onBakeRequest != nil, for: id) }
    }

    private static let open = NSHashTable<LightEditorHost>.weakObjects()
    private let id = UUID()
    let model = HostModel()
    /// Exists only when the build rule for Editor.swift ran.
    static let opensOnTheScene = lightEditorIsChanged
    private let undoManager: UndoManager
    private var savedProject: Project
    private var savedHistory: HistoryTimeline

    /// Give every open file its own undo manager. The file's saved history goes into it.
    public init(url: URL, undoManager: UndoManager) throws {
        let snapshot = try Self.read(url)
        self.url = url
        self.undoManager = undoManager
        requests.storage = model.storage
        requests.product = { [model] in model.document.flatMap { BakeShelf.shared.bake(for: $0.project)?.url } }
        savedProject = snapshot.project
        savedHistory = snapshot.history
        show(snapshot)
        Self.open.add(self)
    }

    /// The tool's engine knows only the project, so this finds the editor that shows it, the one in front first.
    static func ask(_ project: Project) {
        let hosts = open.allObjects.filter { $0.onBakeRequest != nil && $0.model.document?.project == project }
        (hosts.first(where: \.isActive) ?? hosts.first)?.onBakeRequest?()
    }

    /// The tool's six workspaces, by the names its own text table has.
    public static let workspaces = ["Scene", "Sample", "Train", "Compare", "Export", "Door"]
    /// Opens a workspace in the editor whose window is in front and whose `isActive` is true. The tool does not tell which one is open.
    public static func showWorkspace(_ index: Int) { NotificationCenter.default.post(name: .studioWorkspace, object: index) }

    public var view: AnyView { AnyView(EditorRoot(model: model, undoManager: undoManager, requests: requests)) }

    public var isDirty: Bool {
        guard let document = model.document, let history = document.history else { return false }
        // Without saved history the file holds only the project.
        if !history.enrolled && !savedHistory.enrolled { return document.project != savedProject }
        return history != savedHistory
    }

    /// What to save, as it is now. This is cheap, and writing it needs no main actor.
    public func takeSnapshot() throws -> EditorSnapshot {
        guard let document = model.document else { throw CocoaError(.fileNoSuchFile) }
        return try EditorSnapshot(document)
    }

    /// Nothing may be at `url` yet.
    public nonisolated static func write(_ snapshot: EditorSnapshot, to url: URL) throws {
        try snapshot.encoded().write(to: url, options: .withoutOverwriting)
    }

    /// Call after `snapshot` is safely on disk. Edits made since it was taken stay unsaved.
    public func markSaved(_ snapshot: EditorSnapshot, as newURL: URL? = nil) throws {
        savedProject = snapshot.project
        savedHistory = snapshot.history
        if let newURL { url = newURL }
    }

    /// The file has a new name or place, with the same content.
    public func moved(to newURL: URL) { url = newURL }

    /// Reads the file again and drops unsaved edits. A file that can't be read changes nothing.
    public func reload() throws {
        let snapshot = try Self.read(url)
        release()
        savedProject = snapshot.project
        savedHistory = snapshot.history
        show(snapshot)
        onChange?()
    }

    public func close() {
        release()
        requests.close()
        onChange = nil
        onBakeRequest = nil
        Self.open.remove(self)
        BakeShelf.shared.remove(id)
    }

    private static func read(_ url: URL) throws -> StudioDocumentSnapshot {
        try StudioDocumentSnapshot(data: Data(contentsOf: url))
    }

    private func show(_ snapshot: StudioDocumentSnapshot) {
        // This initializer skips `apply(snapshot:previous:)`, which holds the launch check that can call exit().
        let document = StudioDocument(example: snapshot)
        // A stand-in document keeps the tool from creating the app's shared NSDocumentController.
        document.attachHistory(undoManager, document: NSDocument())
        document.gameLink.requests = requests
        model.document = document
        watch(document)
    }

    private func release() {
        guard let document = model.document else { return }
        undoManager.removeAllActions(withTarget: document)
        model.document = nil
    }

    private func watch(_ document: StudioDocument) {
        let id = ObjectIdentifier(document), before = document.history
        withObservationTracking {
            _ = document.project
            _ = document.history
        } onChange: { [weak self] in
            // This fires before the value changes, so report it on the next turn.
            Task { @MainActor in
                guard let self, let document = self.model.document, ObjectIdentifier(document) == id else { return }
                self.requests.compare(before, document.history)
                self.watch(document)
                self.onChange?()
            }
        }
    }
}

@MainActor @Observable final class HostModel {
    var document: StudioDocument?
    var isActive = true
    /// Goes up when a bake arrives, so the editor starts again and shows it.
    var round = 0
    let storage = EditorStorage()
}

struct EditorRoot: View {
    let model: HostModel
    let undoManager: UndoManager
    let requests: EditorRequests
    @Environment(\.appearsActive) private var windowActive

    var body: some View {
        if let document = model.document {
            Editor(document: document)
                .id(model.round)
                .studioHistory(document)
                .id(ObjectIdentifier(document))
                .environment(\.undoManager, undoManager)
                .environment(\.editorStorage, model.storage)
                .environment(\.appearsActive, windowActive && model.isActive)
                .disabled(!model.isActive)
                .hosted(by: requests, isFront: windowActive && model.isActive)
        }
    }
}
