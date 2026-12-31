import Foundation
import StudioKit

// As in ToolBridge.swift: a name declared here wins over the imported one, so the tool's views use this without a change.

/// The tool's engine, with a clear answer for NPCVoice's voice files. The tool's own only names the format it wants.
enum Engine {
    typealias Tool = StudioKit.Engine
    typealias Session = Tool.Session

    static func attachingSpeech(_ data: Data?, named name: String?, to project: Project) throws -> Project {
        if let data, VoiceFile.hasFloatSamples(data) {
            throw StudioError(String(localized: "This WAV has 32-bit float samples, the kind NPCVoice saves. NPCVoice's voice files do not open here yet. Attach a 16-bit mono WAV at 24 kHz."))
        }
        return try Tool.attachingSpeech(data, named: name, to: project)
    }

    // The rest is the tool's own.
    static let controls = Tool.controls, emotions = Tool.emotions, modes = Tool.modes
    static let inputExtensions = Tool.inputExtensions, outputExtension = Tool.outputExtension
    static func preview(_ project: Project, mode: Int, time: Double) throws -> Preview { try Tool.preview(project, mode: mode, time: time) }
    static func export(_ project: Project, to url: URL) throws { try Tool.export(project, to: url) }
    @concurrent static func exportEditor(_ project: Project, as format: String, to url: URL,
                                         document: @MainActor @Sendable () -> (URL?, HistoryTimeline?)) async throws {
        try await Tool.exportEditor(project, as: format, to: url, document: document)
    }
}
