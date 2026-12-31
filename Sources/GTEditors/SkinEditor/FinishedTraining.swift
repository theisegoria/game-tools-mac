import Foundation
import StudioKit
import Synchronization

/// The finished `skin.train` folders that open editors may use. The tool asks by project only, so the shelf is shared.
/// Sharing is safe: a training answers only for a project that would train to the same files.
final class TrainingShelf: Sendable {
    static let shared = TrainingShelf()
    private let trainings = Mutex<[UUID: [SkinTraining]]>([:])

    func set(_ new: [SkinTraining], for editor: UUID) { trainings.withLock { $0[editor] = new } }
    func remove(_ editor: UUID) { trainings.withLock { $0[editor] = nil } }

    /// The newest one that fits, and has `format` when one is named.
    func training(for project: Project, with format: String? = nil) -> SkinTraining? {
        trainings.withLock { $0.values.flatMap { $0 } }
            .filter { $0.fits(project) && (format == nil || $0.file(format!) != nil) }
            .max { $0.record.started < $1.record.started }
    }

    /// Copies the tool's own export out of a finished training. Nothing is trained.
    func copy(_ format: String, for project: Project, to url: URL) throws {
        guard let file = training(for: project, with: format)?.file(format) else {
            guard training(for: project) == nil else {
                throw StudioError(String(localized: "The finished training was made without this output. Use skin.train again and turn on elastic or cloth."))
            }
            throw StudioError(String(localized: "These settings have no finished training. Choose Train, then Start Run."))
        }
        try FileManager.default.copyItem(at: file, to: url)
    }
}

/// The runs in the project, and the finished job that belongs to its settings. The Train workspace lists both. The project is not changed.
func allRuns(_ project: Project) -> [TrainingRecord] {
    guard let record = TrainingShelf.shared.training(for: project)?.record, !project.history.contains(where: { $0.id == record.id }) else { return project.history }
    return [record] + project.history
}

extension TrainingRun {
    /// Always false: the tool would train here, inside the app. Start Run asks for the job `skin.train` instead, which waits for approval.
    func mayTrainHere(_ document: StudioDocument) -> Bool {
        if TrainingShelf.shared.training(for: document.project) != nil {
            error = String(localized: "These settings already have a finished training. Its results are shown here.")
        } else if SkinEditorHost.ask(document.project) {
            error = String(localized: "A training job was requested. Its results appear here when it is finished.")
        } else {
            error = String(localized: "Game Tools trains in a job that waits for approval. Save the project, then use skin.train.")
        }
        return false
    }
}
