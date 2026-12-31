import Foundation
import GTCore
import StudioKit

/// Neural Skin Studio: corrects the skin of a character where one joint bends around one axis.
/// All of it runs on the CPU. Training is a job that waits for a person's approval. Exports that need a trained model copy it from a finished job.
public enum SkinModule: ToolModule {
    public static let descriptor = ModuleDescriptor(
        id: "skin", name: Studio.name, symbol: Studio.symbol, accent: Studio.accent, toolVersion: Studio.version)

    public static let assetKinds = [
        AssetKind(id: kindID, fileExtension: Studio.projectExtension, isFolder: false, inspect: { facts(try SkinFile($0)) },
                  preview: { try picture(SkinFile($0).project, view: "character", maxPixel: $1) }),
        AssetKind(id: trainingKind, fileExtension: SkinTraining.fileExtension, isFolder: true, inspect: { facts(try openTraining($0)) },
                  preview: { try picture(openTraining($0), maxPixel: $1) }),
    ]
    public static let commands = [create, inspect, check, set, preview, export, train]
    public static let jobRunners = [JobRunner(command: "skin.train", run: runTraining)]

    static let kindID = "skin"
    /// A folder with everything the tool exports from one training run. See SkinTraining.
    static let trainingKind = "skintraining"
    static let toolID = "skin"

    static func openTraining(_ url: URL) throws -> SkinTraining {
        do { return try SkinTraining(url) } catch {
            throw CommandError("skin.unreadableTraining", "\(url.lastPathComponent) cannot be read: \(error.localizedDescription)", next: "Run skin.train again.")
        }
    }

    static func facts(_ file: SkinFile) -> JSONValue {
        let project = file.project, history = file.history
        return .object([
            "name": .string(project.name), "formatVersion": .int(project.version),
            "character": project.input == nil ? .string("Sample arm") : .string(project.inputName ?? "glTF"),
            "joint": .int(Int(project["joint"])), "axis": .string(SkinSettings.axes[Int(project["axis"])].uppercased()),
            "controls": .object(Dictionary(uniqueKeysWithValues: SkinSettings.names.map { ($0, SkinSettings.value($0, in: project)) })),
            "contacts": .int(project.importedColliderCount), "paintMarks": .int(project.materialMarks.count), "trainingRuns": .int(project.history.count),
            "history": .object(["saved": .bool(history.enrolled), "steps": .int(history.steps.count), "position": .int(history.cursor),
                                "undo": history.undoName.map(JSONValue.string) ?? .null]),
        ])
    }

    static func facts(_ training: SkinTraining) -> JSONValue {
        let report = training.record.report
        return .object([
            "character": training.project.input == nil ? .string("Sample arm") : .string(training.project.inputName ?? "glTF"),
            "joint": .int(Int(training.project["joint"])), "axis": .string(SkinSettings.axes[Int(training.project["axis"])].uppercased()),
            "modelBytes": report["modelBytes"].map { .int(Int($0)) } ?? .null,
            "meanErrorMm": report["learnedMeanMeters"].map { .number($0 * 1000) } ?? .null,
            "formats": .array(SkinTraining.exports.keys.sorted().filter { training.file($0) != nil }.map(JSONValue.string)),
            "report": .object(report.mapValues(JSONValue.number)),
        ])
    }
}

/// A .nskinproject file with the undo history the tool keeps inside it.
struct SkinFile {
    var project: Project
    var history: HistoryTimeline

    init(_ url: URL) throws {
        do { try self.init(data: Data(contentsOf: url)) } catch {
            throw CommandError("skin.unreadable", "\(url.lastPathComponent) cannot be read: \(error.localizedDescription)",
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
