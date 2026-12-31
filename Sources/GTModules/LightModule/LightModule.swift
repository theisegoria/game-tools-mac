import Foundation
import GTCore
import StudioKit

/// Neural Light Studio: bakes a room's indirect light into a small network.
/// Commands read and write files. Baking trains a network, so it is a job that waits for approval.
/// The tool's light has no real units, so no text here names one.
public enum LightModule: ToolModule {
    public static let descriptor = ModuleDescriptor(
        id: "light", name: Studio.name, symbol: Studio.symbol, accent: Studio.accent, toolVersion: Studio.version)

    public static let assetKinds = [
        AssetKind(id: kindID, fileExtension: Studio.projectExtension, isFolder: false, inspect: { facts(try LightFile($0)) },
                  preview: { try picture(try LightFile($0).project, view: "scene", maxPixel: $1) }),
        AssetKind(id: bakeKind, fileExtension: LightBake.fileExtension, isFolder: true, inspect: { facts(try openBake($0)) },
                  preview: { url, side in
                      let bake = try openBake(url)
                      return bake.manifest.what == .field ? try picture(bake, view: "neural", maxPixel: side) : nil
                  }),
    ]
    public static let commands = [create, inspect, check, set, preview, bake, export]
    public static let jobRunners = [JobRunner(command: "light.bake", run: runBake)]

    static let kindID = "light"
    static let bakeKind = "lightbake"
    static let toolID = "light"

    static func openBake(_ url: URL) throws -> LightBake {
        do { return try LightBake(url) } catch {
            throw CommandError("light.unreadableBake", "\(url.lastPathComponent) cannot be read: \(error.localizedDescription)", next: "Run light.bake again.")
        }
    }

    // MARK: Facts

    static func facts(_ file: LightFile) -> JSONValue {
        let project = file.project, history = file.history, gains = LightBake.gains(project)
        return .object([
            "name": .string(project.name), "formatVersion": .int(project.version),
            "controls": .object(Dictionary(uniqueKeysWithValues: Engine.controls.map { ($0.key, .number(project[$0.key])) })),
            "scene": .string(project.inputName ?? (project.input == nil ? "built-in room" : "glTF")),
            "layers": .array(gains.indices.map { i in
                .object(["id": .string(Project.layerID(i)), "name": .string(project.layerTitle(i)), "gain": .number(shortest(gains[i])),
                         "lights": .int(project.lightIndices(inLayer: i).count)])
            }),
            "lights": project.lights.map { .int($0.count) } ?? .null,
            "stateGroups": .array((project.stateGroups ?? []).map { group in
                .object(["name": .string(group.name), "variants": .array(group.variants.map { .string($0.name) })])
            }),
            "fieldBytes": .int(Engine.byteCount(project)),
            "history": .object(["saved": .bool(history.enrolled), "steps": .int(history.steps.count), "position": .int(history.cursor),
                                "undo": history.undoName.map(JSONValue.string) ?? .null]),
        ])
    }

    static func facts(_ bake: LightBake) -> JSONValue {
        var facts: [String: JSONValue] = [
            "what": .string(bake.manifest.what.rawValue), "toolVersion": .string(bake.manifest.toolVersion), "name": .string(bake.project.name),
            "layers": .int(Int(bake.project["layers"])), "rays": .int(Int(bake.project["rays"])), "epochs": .int(Int(bake.project["epochs"])),
            "files": .array(bake.files.map { .object(["name": .string($0.name), "bytes": .int($0.bytes)]) }),
        ]
        if let report = try? bake.report() {
            facts["samples"] = .int(report.sampleCount)
            facts["heldOut"] = .int(report.heldOutCount)
            facts["methods"] = .array(report.methods.map { m in
                .object(["name": .string(m.id), "bytes": .int(m.bytes), "relativeError": m.heldOut.map(JSONValue.number) ?? .null,
                         "leakError": m.leakSet.map(JSONValue.number) ?? .null])
            })
        }
        return .object(facts)
    }

    /// 0.35 rather than 0.3499999940395355.
    private static func shortest(_ value: Float) -> Double { Double("\(value)") ?? Double(value) }
}

/// A .nlightproject file with the undo history the tool keeps inside it.
struct LightFile {
    var project: Project
    var history: HistoryTimeline

    init(_ url: URL) throws {
        do { try self.init(data: Data(contentsOf: url)) } catch {
            throw CommandError("light.unreadable", "\(url.lastPathComponent) cannot be read: \(error.localizedDescription)",
                               next: "Check that it is a .\(Studio.projectExtension) file from \(Studio.name).")
        }
    }

    init(data: Data) throws {
        history = try HistoryTimeline(data: data, tool: Studio.cli)
        project = try Project.read(history.current)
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
