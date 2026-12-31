import Foundation
import StudioKit

// As in ToolBridge.swift: a name declared here wins over the imported one, so the tool's views use these without a change.
// The tool trains for its Preview workspace, for every export and for two of its studies. Here training is `skin.train`,
// a job that waits for approval, so nothing in this editor trains.

/// The tool's engine without its training.
enum Engine {
    typealias Tool = StudioKit.Engine

    /// Page 4 is the learned preview, which would train. The solver's pose at the same moment takes its place, and says so.
    static func stage(_ project: Project, page: Int, mode: Int, time: Double, convergedReference: Bool = false, volumeGuard: Bool = false) throws -> StageFrame {
        guard page == 4 else {
            return try Tool.stage(project, page: page, mode: mode, time: time, convergedReference: convergedReference, volumeGuard: volumeGuard)
        }
        var pose = project
        pose["bend"] = bend(project, at: time)
        pose["minAngle"] = 0
        pose["overlay"] = 0
        var frame = try Tool.stage(pose, page: 2, mode: 0, time: 0)
        frame.captions = frame.titles.map { $0 == "Reference solve" ? String(localized: "Solver, not the learned skin. Train with skin.train.") : "" }
        // Mode 1 is plain linear blending. It only measures the volumes for the timeline.
        let signals = try Tool.preview(project, mode: 1, time: 0)
        (frame.curves, frame.labels, frame.duration) = (signals.curves, signals.labels, signals.duration)
        return frame
    }

    /// Degrees. The same cycle as the tool's: from the largest bend to the smallest and back.
    static func bend(_ project: Project, at time: Double) -> Double {
        let low = min(135, max(0, project["minAngle"])), high = max(low, min(135, project.values["maxAngle"] ?? 135, project["bend"]))
        return low + (high - low) * (0.5 + 0.5 * cos(2 * .pi * time))
    }

    /// Only reached from TrainingRun, which `mayTrainHere` stops first.
    static func train(_ project: Project, progress: @escaping TrainingProgress) throws -> [String: Double] {
        throw StudioError("Not available in Game Tools.")
    }

    static func export(_ project: Project, to url: URL) throws { try TrainingShelf.shared.copy("nskinmodel", for: project, to: url) }
    static func exportChoice(_ project: Project, name: String, to url: URL) throws {
        var format = SkinTraining.exports.first { $0.value.tool == name }?.key ?? "nskinmodel"
        // As in the tool: the animation's own ending decides.
        if format == "gltf", url.pathExtension.lowercased() == "glb" { format = "glb" }
        if format == "glb", url.pathExtension.lowercased() != "glb" { throw StudioError("Choose a .glb file for Animated GLB.") }
        try TrainingShelf.shared.copy(format, for: project, to: url)
    }

    /// Only the tool's own launch check calls this, and it never runs here.
    static func preview(_ project: Project, mode: Int, time: Double) throws -> StudioKit.Preview { throw StudioError("Not available in Game Tools.") }

    // The rest is the tool's own.
    static let controls = Tool.controls, inputExtensions = Tool.inputExtensions, outputExtension = Tool.outputExtension
    @concurrent static func importedJointCount(_ data: Data, matching project: Project? = nil) async throws -> Int {
        try await Tool.importedJointCount(data, matching: project)
    }
    static func importCharacter(_ data: Data, from url: URL, replacing original: Project) throws -> (project: Project, vertices: Int) {
        try Tool.importCharacter(data, from: url, replacing: original)
    }
    @concurrent static func writeEditorExport(to destination: URL, document: @MainActor @Sendable () -> (URL?, HistoryTimeline?),
                                              write: @Sendable (URL) throws -> Void) async throws {
        try await Tool.writeEditorExport(to: destination, document: document, write: write)
    }
}

/// The release study trains first. A value of this type can't exist, so its sheet shows the message below.
struct DentReleasePreview: Sendable {
    typealias Frame = StudioKit.DentReleasePreview.Frame
    typealias HeldLoad = StudioKit.DentReleasePreview.HeldLoad
    private let none: Never
    init(project: Project, handle: Int, depthMM: Int, drag: Int) throws {
        throw StudioError(String(localized: "The dent release study trains a model first, so it is not available here. Use it in Neural Skin Studio."))
    }
    var frames: [Frame] { switch none {} }
    var handleCount: Int { switch none {} }
    var mode: DentRelease { switch none {} }
    var integrated: ReleaseTiming { switch none {} }
    var fitted: ReleaseTiming { switch none {} }
    var maxErrorMM: Double { switch none {} }
    var rmsErrorMM: Double { switch none {} }
    var heldLoad: HeldLoad? { switch none {} }
}

/// The point load study only solves, but its export for a game trains a model.
struct PointLoadStudy: Sendable {
    typealias Tool = StudioKit.PointLoadStudy
    typealias Check = Tool.Check
    typealias Row = Tool.Row
    typealias Score = Tool.Score
    typealias Summary = Tool.Summary
    typealias Report = Tool.Report
    private let tool: Tool
    init(project: Project, vertex: Int? = nil, progress: @escaping @Sendable (Int, Int) -> Void) throws {
        tool = try Tool(project: project, vertex: vertex, progress: progress)
    }
    var report: Report { tool.report }
    func json() throws -> Data { try tool.json() }
    func export(to url: URL) throws {
        throw StudioError(String(localized: "These game files need a newly trained model, so they are not available here. Use Neural Skin Studio."))
    }
}
