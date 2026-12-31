import Foundation
import StudioKit

// As in ToolBridge.swift: a name declared here wins over the imported one, so the tool's views use these without a change.
// The tool trains when someone starts a run, looks at learned motion, exports it or opens the timing study.
// Here training is `motion.train`, a job that waits for approval, so the editor asks for it and never trains.

/// The tool's engine without its training.
enum Engine {
    typealias Tool = StudioKit.Engine

    static var needsRun: StudioError { StudioError(String(localized: "Learned motion comes from a training run. Use motion.train, then export the run.")) }

    static func train(_ project: Project, source: URL? = nil, session: MotionCache? = nil, progress: @escaping TrainingProgress) throws -> [String: Double] {
        throw needsRun
    }
    /// Mode 0 is the classical controller. The others show learned weights.
    static func stage(_ project: Project, page: Int, mode: Int, time: Double, source: URL? = nil, session: MotionCache? = nil) throws -> StageFrame {
        guard page != 2 || mode == 0 else { throw needsRun }
        return try Tool.stage(project, page: page, mode: mode, time: time, source: source, session: session)
    }
    static func export(_ project: Project, to url: URL, source: URL? = nil) throws {
        guard project["learned"] <= 0.5 else { throw needsRun }
        try Tool.export(project, to: url, source: source)
    }
    static func exportChoice(_ project: Project, name: String, to url: URL, source: URL? = nil, session: MotionCache? = nil) throws {
        guard name != "Networks", name != "Model" || project["learned"] <= 0.5 else { throw needsRun }
        try Tool.exportChoice(project, name: name, to: url, source: source, session: session)
    }
    /// The editor passes Resources/Runtime, which belongs to another studio here.
    static func copyRuntime(_ runtime: URL, to target: URL) throws {
        let own = runtime.deletingLastPathComponent().appending(path: "MotionRuntime/Runtime", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: own.path) else { throw StudioError("Runtime files are missing from this build.") }
        try Tool.copyRuntime(own, to: target)
    }

    // The rest is the tool's own.
    static let controls = Tool.controls, weighting = Tool.weighting
    static let inputExtensions = Tool.inputExtensions, outputExtension = Tool.outputExtension
    static func bipedPreview(_ project: Project, source: URL? = nil) throws -> (report: BipedReadiness, time: Double) {
        try Tool.bipedPreview(project, source: source)
    }
    @concurrent static func writeEditorExport(to destination: URL, document: @MainActor @Sendable () -> (URL?, HistoryTimeline?),
                                              write: @Sendable (URL) async throws -> Void) async throws {
        try await Tool.writeEditorExport(to: destination, document: document, write: write)
    }
}

extension TrainingRecord {
    /// The tool calls this first when someone presses Start Run, and shows the error. A run of its own would leave a failed entry in the project.
    init(project: Project) throws {
        // Only the tool's TrainingRun calls it, on the main actor.
        let asked = MainActor.assumeIsolated { MotionEditorHost.ask(project) }
        throw StudioError(asked ? String(localized: "A training run was requested. Its result appears in the project's files when it is finished.")
                                : String(localized: "This editor does not train. Use motion.train."))
    }
}

/// The timing study fits controllers as soon as it opens. A value of this type can't exist.
struct StanceSummary: Sendable {
    typealias Selection = StudioKit.StanceSummary.Selection
    typealias Timing = StudioKit.StanceSummary.Timing
    typealias Comparison = StudioKit.StanceSummary.Comparison
    private let none: Never
    init(conditioned: Bool) throws {
        throw StudioError(String(localized: "The timing study trains controllers. Open it in Neural Motion Studio."))
    }
    var comparisons: [Comparison] { switch none {} }
    var json: Data { switch none {} }
    var conditioned: Bool { switch none {} }
}
