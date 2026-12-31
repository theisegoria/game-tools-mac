import AppKit
import NeuralClothKit
import SwiftUI

/// Neural Cloth Studio's own editor for one `.nclothproject`, without the tool's window, project list or training queue.
/// It never writes the open project. Take a snapshot, write it with `write(_:to:)`, then call `markSaved(_:as:)`.
/// It never trains either: it asks through `onTrainRequest`, and shows a finished training from `trainings`.
@MainActor public final class ClothEditorHost: HostedEditor {
    public let requests = EditorRequests()
    /// Called on the main actor after the project or its model changes.
    public var onChange: (() -> Void)?
    public private(set) var url: URL
    /// Set to false while the editor's tab is hidden. It then ignores its shortcuts, and playback rests.
    public var isActive: Bool {
        get { model.isActive }
        set {
            model.isActive = newValue
            if newValue { EditorRequests.front = requests }
        }
    }
    /// Cloth projects that may hold a finished training, such as the results of `cloth.train`. The editor offers the first model
    /// that was trained from exactly the open project. Set it again when a job ends.
    public var trainings: [URL] = [] { didSet { lookForTraining() } }
    /// The person asked for a training and none fits. Save the project, then run `cloth.train`.
    public var onTrainRequest: (() -> Void)?

    private static let open = NSHashTable<ClothEditorHost>.weakObjects()
    static var front: ClothEditorHost? { open.allObjects.first { $0.requests === EditorRequests.front } }
    let model = HostModel()
    private let undoManager: UndoManager
    private var saved: ClothFolder
    private var search: Task<Void, Never>?

    /// Give every open project its own undo manager.
    public init(url: URL, undoManager: UndoManager) throws {
        self.url = url
        self.undoManager = undoManager
        requests.storage = model.storage
        saved = try ClothFolder(url)
        model.use = { [weak self] in self?.useTraining() }
        show(saved)
        Self.open.add(self)
    }

    public var view: AnyView { AnyView(EditorRoot(model: model, undoManager: undoManager, requests: requests)) }

    /// Compares with the saved project, so undoing every edit makes it clean again.
    public var isDirty: Bool {
        guard let document = model.studio?.documents.first else { return false }
        return !ClothFolder(document).hasSameContent(as: saved)
    }

    /// What to save, as it is now. This is cheap, and writing it needs no main actor.
    public func takeSnapshot() throws -> ClothSnapshot {
        guard let document = model.studio?.documents.first else { throw CocoaError(.fileNoSuchFile) }
        return ClothSnapshot(ClothFolder(document), over: url)
    }

    /// Writes a new project folder. Nothing may be at `url` yet. The same snapshot gives the same content every time.
    public nonisolated static func write(_ snapshot: ClothSnapshot, to url: URL) throws {
        try ClothFolder.unpack(snapshot.packed().data, to: url)
    }

    /// Call after `snapshot` is safely on disk. Edits made since it was taken stay unsaved.
    public func markSaved(_ snapshot: ClothSnapshot, as newURL: URL? = nil) throws {
        saved = snapshot.folder
        if let files = snapshot.files { saved.files = files }
        if let newURL { url = newURL }
        guard let studio = model.studio, !studio.documents.isEmpty else { return }
        studio.documents[0].savedModels = saved.files
        nameDocument(studio)
        studio.documents[0].isEdited = isDirty
    }

    /// The project has a new name or place, with the same content.
    public func moved(to newURL: URL) {
        url = newURL
        if let studio = model.studio, !studio.documents.isEmpty { nameDocument(studio) }
    }
    private func nameDocument(_ studio: StudioModel) {
        studio.documents[0].url = url
        studio.documents[0].source = url.lastPathComponent
    }

    /// Reads the project again and drops unsaved edits. A project that can't be read changes nothing.
    public func reload() throws {
        let folder = try ClothFolder(url)
        release()
        saved = folder
        show(folder)
        onChange?()
    }

    public func close() {
        release()
        requests.close()
        onChange = nil
        onTrainRequest = nil
        Self.open.remove(self)
    }

    private func show(_ folder: ClothFolder) {
        // No sounds, no saved training queue and no clean-up of the tool's checkpoints.
        let studio = StudioModel(sounds: SilentSounds(), pruneCheckpoints: false, queueStore: nil)
        studio.undoManager = undoManager
        studio.checkpointDirectory = FileManager.default.temporaryDirectory.appending(path: "No cloth checkpoints", directoryHint: .isDirectory)
        // Not openProject, which adds the file to the tool's list of recent projects.
        studio.add(folder.document(at: url))
        model.message = folder.note
        model.studio = studio
        watch(studio)
        lookForTraining()
    }

    private func release() {
        search?.cancel()
        model.finished = nil
        guard let studio = model.studio else { return }
        undoManager.removeAllActions(withTarget: studio)
        model.studio = nil
        studio.isPlaying = false
        studio.frameExport?.cancel()
        studio.documents.removeAll()
        studio.evaluateCurrent()   // with no project left, this only stops the measurement that is running
    }

    private func watch(_ studio: StudioModel) {
        withObservationTracking {
            _ = studio.documents
        } onChange: { [weak self, weak studio] in
            // This fires before the value changes, so look at it on the next turn.
            Task { @MainActor in
                guard let self, let studio, studio === self.model.studio, !studio.documents.isEmpty else { return }
                let dirty = self.isDirty
                if studio.documents[0].isEdited != dirty { studio.documents[0].isEdited = dirty }
                self.watch(studio)
                self.lookForTraining()
                self.onChange?()
            }
        }
    }

    // MARK: Training

    /// The tool's queue asks this before it adds a job. See targets/cloth.yml.
    static func askToTrain(_ studio: StudioModel) {
        guard let host = open.allObjects.first(where: { $0.model.studio === studio }) else { return }
        if host.model.finished != nil {
            host.model.message = String(localized: "These settings already have a finished training. Choose Use This Model.")
        } else if let ask = host.onTrainRequest {
            host.model.message = String(localized: "Training runs as a job in Game Tools. Its result appears here when it is finished.")
            ask()
        } else {
            host.model.message = String(localized: "Game Tools trains in a job that waits for approval. Save the project, then use cloth.train.")
        }
    }

    /// Looks in the background, a moment after the last edit: comparing means hashing every frame of the motion.
    private func lookForTraining() {
        search?.cancel()
        guard !trainings.isEmpty, let document = model.studio?.documents.first else { model.finished = nil; return }
        let project = document.project, current = document.model, files = trainings, id = document.id
        search = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            let found = await Task.detached(priority: .utility) { ClothFolder.training(for: project, in: files) }.value
            guard !Task.isCancelled, let self, self.model.studio?.documents.first?.id == id else { return }
            let new = found == current ? nil : found
            if self.model.finished != new { self.model.finished = new }
        }
    }

    /// One step to undo.
    private func useTraining() {
        guard let studio = model.studio, let id = studio.documents.first?.id, let trained = model.finished else { return }
        model.finished = nil
        model.message = nil
        studio.replaceModel(of: id, with: trained, action: String(localized: "Use This Model"))
        studio.evaluateCurrent()
    }
}

@MainActor @Observable final class HostModel {
    var studio: StudioModel?
    var isActive = true
    /// A trained model that fits the open project and isn't in it.
    var finished: NeuralClothModel?
    var message: String?
    @ObservationIgnored var use: () -> Void = {}
    let storage = EditorStorage()
}
