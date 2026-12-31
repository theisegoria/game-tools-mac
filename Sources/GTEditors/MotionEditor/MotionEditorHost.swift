import AppKit
import SwiftUI
import StudioKit

/// Neural Motion Studio's own editor for one `.nmotionproject` file, without a document window.
/// It never writes the file. Take a snapshot, write it with `write(_:to:)`, then call `markSaved(_:as:)`.
/// It never trains either: `onTrainingRequest` tells the app, which runs `motion.train`. Show a finished run with `add(run:)`.
@MainActor public final class MotionEditorHost: HostedEditor {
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

    /// Import, Clips, Match, Train and Export, from 0 to 4.
    public var workspace: Int {
        get { model.storage.values["workspace"] as? Int ?? 2 }
        set { model.storage.values["workspace"] = min(max(newValue, 0), Workspace.names.count - 1) }
    }
    /// The person pressed Start Run. Save the file, then run `motion.train`. Without this the editor names the command.
    public var onTrainingRequest: (() -> Void)?

    private static let open = NSHashTable<MotionEditorHost>.weakObjects()
    let model = HostModel()
    private let undoManager: UndoManager
    private var savedProject: Project
    private var savedHistory: HistoryTimeline

    /// Give every open file its own undo manager. The file's saved history goes into it.
    public init(url: URL, undoManager: UndoManager) throws {
        let snapshot = try Self.read(url)
        self.url = url
        self.undoManager = undoManager
        requests.storage = model.storage
        savedProject = snapshot.project
        savedHistory = snapshot.history
        show(snapshot)
        Self.open.add(self)
    }

    /// The tool's code knows only the project, so this finds the editor that shows it, the one in front first.
    static func ask(_ project: Project) -> Bool {
        let hosts = open.allObjects.filter { $0.onTrainingRequest != nil && $0.model.document?.project == project }
        guard let host = hosts.first(where: \.isActive) ?? hosts.first else { return false }
        host.onTrainingRequest?()
        return true
    }

    /// Puts the report and charts of a finished `motion.train` run in the project's run history, as one step to undo.
    /// They then show in the Train page, here and in Neural Motion Studio.
    public func add(run folder: URL) throws {
        let record = try JSONDecoder().decode(TrainingRecord.self, from: Data(contentsOf: folder.appending(path: "Record.json")))
        guard record.valid, record.state == .completed else { throw CocoaError(.fileReadCorruptFile) }
        guard let document = model.document, !document.project.history.contains(where: { $0.id == record.id }) else { return }
        var next = document.project
        next.record(record)
        document.change(next, undo: undoManager, name: studioString("Training results"))
    }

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
        onTrainingRequest = nil
        Self.open.remove(self)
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
