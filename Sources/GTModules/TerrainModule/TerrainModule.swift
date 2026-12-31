import Foundation
import GTCore
import TerrainStudioKit

/// Terrain Studio: landscapes with rivers, erosion, digging, caves and plants.
/// Training is the only work on the GPU. It is a job that waits for a person's approval.
public enum TerrainModule: ToolModule {
    public static let descriptor = ModuleDescriptor(
        id: "terrain", name: Studio.name, symbol: Studio.symbol, accent: Studio.accent, toolVersion: Studio.version)

    public static let assetKinds = [
        AssetKind(id: kindID, fileExtension: Studio.projectExtension, isFolder: false, inspect: { facts(try TerrainFile($0)) },
                  preview: { try picture(TerrainFile($0).project, view: "shaded", maxPixel: $1, quick: true) }),
        AssetKind(id: modelKind, fileExtension: "terrainmodel", isFolder: false, inspect: { try modelFacts($0) }),
    ]
    public static let commands = [create, inspect, check, set, preview, export, train]
    public static let jobRunners = [JobRunner(command: "terrain.train", run: runTraining)]

    static let kindID = "terrain"
    /// The JSON that `terrain-studio train` and `train-unet` write.
    static let modelKind = "terrain-model"
    static let toolID = "terrain"

    static func facts(_ file: TerrainFile) -> JSONValue {
        let project = file.project, history = file.history
        return .object([
            "name": .string(project.name), "formatVersion": .int(project.version), "size": .int(project.samplesPerSide),
            "landform": project.input == nil ? .string(project.sourceLandform.rawValue) : .null,
            "heightsFrom": project.inputName.map(JSONValue.string) ?? .null,
            "controls": .object(Dictionary(uniqueKeysWithValues: TerrainSettings.controls.map { ($0.key, .number(project[$0.key])) })),
            "strokes": .array((project.brushes ?? []).map {
                .object(["kind": .string($0.kind.rawValue), "radius": .number($0.radius), "strength": .number($0.strength), "enabled": .bool($0.enabled)])
            }),
            "scatter": .array((project.scatterLayers ?? []).map {
                .object(["id": .string($0.id), "enabled": .bool($0.enabled), "density": .number($0.densityPerHectare), "seed": .int(Int($0.seed))])
            }),
            "caves": .int(project.volume?.active.count ?? 0),
            "location": project.gridReference.map { .object(["easting": .number($0.eastingM), "northing": .number($0.northingM), "datum": .number($0.datumM)]) } ?? .null,
            "history": .object(["saved": .bool(history.enrolled), "steps": .int(history.steps.count), "position": .int(history.cursor),
                                "undo": history.undoName.map(JSONValue.string) ?? .null]),
        ])
    }
}

/// A .terrainproject file with the undo history the tool keeps inside it.
struct TerrainFile {
    var project: Project
    var history: HistoryTimeline

    init(_ url: URL) throws {
        do { try self.init(data: Data(contentsOf: url)) } catch {
            throw CommandError("terrain.unreadable", "\(url.lastPathComponent) cannot be read: \(error.localizedDescription)",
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
