import Foundation
import GTCore
import VoxelOctreeBakerKit

/// Voxel Octree Baker: meshes and terrain become sparse voxel octrees.
/// A project holds the mesh and its settings. Baking one is a job. Nothing in this tool trains a network.
public enum VoxelModule: ToolModule {
    public static let descriptor = ModuleDescriptor(
        id: "voxel", name: Studio.name, symbol: Studio.symbol, accent: Studio.accent, toolVersion: Studio.version)

    public static let assetKinds = [
        AssetKind(id: kindID, fileExtension: Studio.projectExtension, isFolder: false, inspect: { facts(try VoxelFile($0)) },
                  // Terrain has no quick picture: the tool would have to bake it.
                  preview: { url, side in
                      let project = try VoxelFile(url).project
                      return project.isTerrain ? nil : try picture(project, view: "shaded", maxPixel: side)
                  }),
        AssetKind(id: bakeKind, fileExtension: Engine.outputExtension, isFolder: false, inspect: { try bakeFacts($0) },
                  preview: { try picture(bake: $0, maxPixel: $1) }),
    ]
    public static let commands = [create, inspect, check, set, preview, bake, export]
    public static let jobRunners = [JobRunner(command: "voxel.bake", run: runBake)]

    static let kindID = "voxel"
    static let bakeKind = "voxelbake"
    static let toolID = "voxel"

    // MARK: Facts

    static func facts(_ file: VoxelFile) -> JSONValue {
        let project = file.project, history = file.history
        return .object([
            "name": .string(project.name), "formatVersion": .int(project.version),
            "source": .string(source(project)), "sourceFile": project.inputName.map(JSONValue.string) ?? .null,
            "sourceBytes": .int(project.input?.count ?? 0),
            "controls": .object(Dictionary(uniqueKeysWithValues: Engine.controls.map { ($0.key, .number(project[$0.key])) })),
            "solid": .bool(project.solid == true), "shellParity": .bool(project.shellParity == true),
            "metal": .bool(project.metal == true), "partitioned": .bool(project.partitioned == true),
            "pose": project.morphPose.map { .object(["clip": .int($0.clip), "seconds": .number($0.seconds)]) } ?? .null,
            "edits": .array((project.edits ?? []).map { edit in
                var row: [String: JSONValue] = ["operation": .string(edit.operation.rawValue), "center": point(edit.center), "radius": .number(edit.radius)]
                if let end = edit.end { row["end"] = point(end) }
                if let material = edit.material { row["material"] = .string(material.rawValue) }
                if let roughness = edit.roughness { row["roughness"] = .int(Int(roughness)) }
                return .object(row)
            }),
            "digs": .int(project.terrainDigs?.count ?? 0),
            "history": .object(["saved": .bool(history.enrolled), "steps": .int(history.steps.count), "position": .int(history.cursor),
                                "undo": history.undoName.map(JSONValue.string) ?? .null]),
        ])
    }

    private static func point(_ p: SIMD3<Double>) -> JSONValue { .array([.number(p.x), .number(p.y), .number(p.z)]) }

    static func source(_ project: Project) -> String {
        project.isVolume ? "distance bricks" : project.isTerrain ? "terrain" : project.isOctree ? "octree" : project.input == nil ? "built-in" : "mesh"
    }

    /// What the tool's own `inspect` says. It reads the whole file and checks its sums.
    static func bakeFacts(_ url: URL) throws -> JSONValue {
        let report: JSONValue
        do { report = try JSONDecoder().decode(JSONValue.self, from: Data(Engine.run(["inspect", url.path, "--json"]).utf8)) } catch {
            throw CommandError("voxel.unreadable", "\(url.lastPathComponent) cannot be read: \(error.localizedDescription)", next: "Run voxel.bake again.")
        }
        guard case .object(let tool) = report else { throw CommandError("voxel.unreadable", "\(url.lastPathComponent) has no facts.") }
        var facts: [String: JSONValue] = [:]
        // cellMeters rather than voxel_size_m. Anything the tool adds later keeps its own words.
        let names = ["voxel_size_m": "cellMeters", "origin_m": "originMeters", "voxels": "cells"]
        for (key, value) in tool {
            let words = key.split(separator: "_")
            facts[names[key] ?? words.dropFirst().reduce(String(words[0])) { $0 + $1.capitalized }] = value
        }
        facts["bytes"] = .int(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        facts["solid"] = facts["solid"] ?? false
        return .object(facts)
    }
}

/// A .svoproject file with the undo history the tool keeps inside it.
struct VoxelFile {
    var project: Project
    var history: HistoryTimeline

    init(_ url: URL) throws {
        do { try self.init(data: Data(contentsOf: url)) } catch {
            throw CommandError("voxel.unreadable", "\(url.lastPathComponent) cannot be read: \(error.localizedDescription)",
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
