import FaceAnimationStudioKit
import Foundation
import GTCore

/// Face Animation Studio: a timed line of speech and an emotion become face motion.
/// It trains nothing and needs no jobs. These commands play no sound either.
public enum FaceModule: ToolModule {
    public static let descriptor = ModuleDescriptor(
        id: "face", name: Studio.name, symbol: Studio.symbol, accent: Studio.accent, toolVersion: Studio.version, licenseNotes: [S11Credit.text])

    public static let assetKinds = [
        AssetKind(id: kindID, fileExtension: Studio.projectExtension, isFolder: false, inspect: { facts(try FaceFile($0)) },
                  preview: { try picture(FaceFile($0).project, view: "face", time: nil, maxPixel: min($1, 512)) }),
    ]
    public static let commands = [create, inspect, check, set, preview, export]

    static let kindID = "face"
    static let toolID = "face"

    static func facts(_ file: FaceFile) -> JSONValue {
        let project = file.project, history = file.history, session = try? Engine.Session(project)
        return .object([
            "name": .string(project.name), "formatVersion": .int(project.version),
            "emotion": .string(emotion(of: project)), "language": .string(project.language ?? "en"),
            "controls": .object(Dictionary(uniqueKeysWithValues: Engine.controls.map { ($0.key, .number(project[$0.key])) })),
            "line": project.input == nil ? "the tool's sample line" : .string(project.inputName ?? "speech-info.json"),
            "duration": session.map { .number($0.duration) } ?? .null, "phonemes": session.map { .int($0.phonemes.count) } ?? .null,
            "speech": project.speechData.map { .object(["name": .string(project.speechName ?? ""), "bytes": .int($0.count)]) } ?? .null,
            "sentenceText": project.emotionText.map { .bool($0.enabled) } ?? .null,
            "gazeTargets": .int(project.gazeTargets?.count ?? 0), "reactions": .int(project.reactionCues?.count ?? 0),
            "editedVisemes": .array((project.poseEdits ?? [:]).filter { !$0.value.isEmpty }.keys.sorted().map(JSONValue.string)),
            "history": .object(["saved": .bool(history.enrolled), "steps": .int(history.steps.count), "position": .int(history.cursor),
                                "undo": history.undoName.map(JSONValue.string) ?? .null]),
        ])
    }

    static func emotion(of project: Project) -> String { Engine.emotions[Int(project["emotion"].rounded())] }
}

/// A .faceproject file with the undo history the tool keeps inside it.
struct FaceFile {
    var project: Project
    var history: HistoryTimeline

    init(_ url: URL) throws {
        do { try self.init(data: Data(contentsOf: url)) } catch {
            throw CommandError("face.unreadable", "\(url.lastPathComponent) cannot be read: \(error.localizedDescription)",
                               next: "Check that it is a .\(Studio.projectExtension) file from \(Studio.name).")
        }
    }

    init(data: Data) throws {
        history = try HistoryTimeline(data: data, tool: Studio.cli)
        project = try Project.read(history.current)
    }

    init(new project: Project) throws {
        self.project = project
        history = try HistoryTimeline(data: project.encoded(), tool: Studio.cli)
    }

    /// The file's bytes after a change. The change joins the history when the file keeps one, as in the tool's editor.
    /// Throws when a newer version of the tool wrote fields that this one would drop.
    func changed(to next: Project, step: String) throws -> Data {
        guard next != project else { return try history.encoded() }
        try UnknownFields.check(history.current, saved: project.encoded(), tool: Studio.name) { _ = try Project.read($0) }
        var history = history
        try history.record(next.encoded(), op: step)
        return try history.encoded()
    }
}
