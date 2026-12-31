import Foundation
import GTCore
import HapticComposerKit

/// Haptic Composer: rules that turn game contacts into controller feedback.
/// Commands only read and write files. None of them plays a sound or drives a controller.
public enum HapticModule: ToolModule {
    public static let descriptor = ModuleDescriptor(
        id: "haptic", name: Studio.name, symbol: Studio.symbol, accent: Studio.accent, toolVersion: Studio.version)

    public static let assetKinds = [
        AssetKind(id: kindID, fileExtension: Studio.projectExtension, isFolder: false, inspect: { facts(try RuleFile($0)) }),
    ]
    public static let commands = [create, inspect, check, set, render, export]

    static let kindID = "haptic"
    static let toolID = "haptic"

    static func facts(_ file: RuleFile) -> JSONValue {
        let project = file.project, bench = project.bench, history = file.history
        return .object([
            "name": .string(project.name), "formatVersion": .int(project.version),
            "controls": .object(Dictionary(uniqueKeysWithValues: Engine.controls.map { ($0.key, .number(project[$0.key])) })),
            "bench": .object(["kind": .string(bench.kind), "a": .string(bench.a), "b": .string(bench.b), "speed": .number(bench.speed),
                              "force": .number(bench.force), "width": .number(bench.width), "single": .bool(bench.singleEvent)]),
            "rules": .array(bench.rules.map { rule in
                .object(["id": .string(rule.id), "kind": .string(rule.kind), "material": rule.material.map(JSONValue.string) ?? .null,
                         "tag": rule.tag.map(JSONValue.string) ?? .null, "gain": .number(rule.gain), "pitch": .number(rule.pitch), "damping": .number(rule.damping)])
            }),
            "materials": .array(bench.materials.map { .object(["id": .string($0.id), "name": .string($0.name)]) }),
            "states": .bool(bench.states != nil), "press": .bool(bench.press != nil),
            "contacts": project.input.flatMap(contactCount).map(JSONValue.int) ?? .null,
            "contactsFrom": project.inputName.map(JSONValue.string) ?? .null,
            "history": .object(["saved": .bool(history.enrolled), "steps": .int(history.steps.count), "position": .int(history.cursor),
                                "undo": history.undoName.map(JSONValue.string) ?? .null]),
        ])
    }

    static func contactCount(_ data: Data) -> Int? {
        (try? JSONDecoder().decode(JSONValue.self, from: data))?["events"]?.arrayValue?.count
    }
}

/// A .hapticrules file with the undo history the tool keeps inside it.
struct RuleFile {
    var project: Project
    var history: HistoryTimeline

    init(_ url: URL) throws {
        do { try self.init(data: Data(contentsOf: url)) } catch {
            throw CommandError("haptic.unreadable", "\(url.lastPathComponent) cannot be read: \(error.localizedDescription)",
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
