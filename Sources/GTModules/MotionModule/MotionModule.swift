import Foundation
import GTCore
import NeuralMotionStudioKit

/// Neural Motion Studio: a controller that picks its next pose from animation clips.
/// Training runs on the CPU. It is a job that waits for a person's approval.
public enum MotionModule: ToolModule {
    public static let descriptor = ModuleDescriptor(
        id: "motion", name: Studio.name, symbol: Studio.symbol, accent: Studio.accent, toolVersion: Studio.version,
        // From the tool's NOTICE. The app must show it, because it contains the mannequin.
        licenseNotes: ["The mannequin and its shading are adapted from Neural Biped Studio, Copyright 2026 Benjamin Haire, Apache License 2.0. Its joint positions come from Human Base Meshes 1.4.1 by Blender Studio and the Blender community (blender.org), released under CC0."])

    public static let assetKinds = [
        AssetKind(id: kindID, fileExtension: Studio.projectExtension, isFolder: false, inspect: { facts(try MotionFile($0)) },
                  preview: { try picture(MotionFile($0).project, view: "clip", time: 0.25, maxPixel: $1) },
                  // A run's report and the undo history join the project later. Neither changes what a training makes.
                  content: { try MotionFile($0).project.withoutHistory.encoded() }),
        AssetKind(id: runKind, fileExtension: MotionRun.fileExtension, isFolder: true, inspect: { try MotionRun($0).facts }),
    ]
    public static let commands = [create, inspect, check, set, preview, export, train]
    public static let jobRunners = [JobRunner(command: "motion.train", run: runTraining)]

    static let kindID = "motion"
    static let runKind = "motionrun"
    static let toolID = "motion"

    static func facts(_ file: MotionFile) -> JSONValue {
        let project = file.project, history = file.history
        let controls = MotionSettings.controls.map { ($0.key, JSONValue.number(project.values[$0.key] ?? $0.initial)) }
        return .object([
            "name": .string(project.name), "formatVersion": .int(project.version),
            "clips": .array(file.clips.enumerated().map { i, clip in
                .object(["number": .int(i + 1), "name": .string(clip.name), "commercialUse": .string(clip.commercialUse.rawValue),
                         "motion": project.origin(of: clip.id)?.motion.map { .string($0.rawValue) } ?? .null])
            }),
            "generated": .bool(project.input == nil),
            "controls": .object(Dictionary(uniqueKeysWithValues: controls)),
            "switches": .object(MotionSettings.switches.mapValues { .bool($0.get(project)) }),
            "up": project["up"] > 0.5 ? "z" : "y",
            "tag": project.matchTag.map(JSONValue.string) ?? .null, "tags": .array(project.motionTags.map(JSONValue.string)),
            "ranges": .int(project.marks.count), "rig": project.targetName.map(JSONValue.string) ?? .null,
            "runs": .int(project.history.count), "commercialUse": .string(file.commercialUse.rawValue),
            "history": .object(["saved": .bool(history.enrolled), "steps": .int(history.steps.count), "position": .int(history.cursor),
                                "undo": history.undoName.map(JSONValue.string) ?? .null]),
        ])
    }
}

/// A .nmotionproject file with the undo history the tool keeps inside it.
struct MotionFile {
    struct Clip { let id: UUID; let name: String; let commercialUse: CommercialUse }

    let project: Project
    let history: HistoryTimeline
    /// In the tool's order. A project without clips uses the motion that the tool generates.
    let clips: [Clip]
    /// The tool's own rule: yes only when every source says yes.
    let commercialUse: CommercialUse

    init(_ url: URL) throws {
        do { try self.init(data: Data(contentsOf: url)) } catch {
            throw CommandError("motion.unreadable", "\(url.lastPathComponent) cannot be read: \(error.localizedDescription)",
                               next: "Check that it is a .\(Studio.projectExtension) file from \(Studio.name).")
        }
    }

    init(data: Data) throws {
        history = try HistoryTimeline(data: data, tool: Studio.cli)
        project = try Project.read(history.current)
        // The tool's library doesn't show its clip list, so read the names from the file.
        struct Stored: Decodable {
            struct Origin: Decodable { let commercialUse: CommercialUse? }
            struct Clip: Decodable { let id: UUID; let name: String; let origin: Origin? }
            let inputName: String?
            let inputOrigin: Origin?
            let additionalClips: [Clip]?
        }
        let stored = try JSONDecoder().decode(Stored.self, from: history.current)
        let own = project.input == nil
        clips = [Clip(id: project.firstClipID, name: stored.inputName ?? project.name, commercialUse: own ? .yes : stored.inputOrigin?.commercialUse ?? .unknown)]
            + (stored.additionalClips ?? []).map { Clip(id: $0.id, name: $0.name, commercialUse: $0.origin?.commercialUse ?? .unknown) }
        // The file doesn't say who made a rig.
        let uses = clips.map(\.commercialUse) + (project.targetName == nil ? [] : [.unknown])
        commercialUse = uses.contains(.no) ? .no : uses.allSatisfy { $0 == .yes } ? .yes : .unknown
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

    var licenses: [PartLicense] {
        guard project.input != nil else { return [PartLicense(part: "Motion generated by \(Studio.name)", license: "Apache-2.0")] }
        return clips.map { PartLicense(part: $0.name, license: "commercial use: \($0.commercialUse.rawValue)") }
            + (project.targetName.map { [PartLicense(part: $0, license: "unknown")] } ?? [])
    }

    /// What the file says about its clips, with what the person said when the project was made. A clip that may not be sold always decides.
    func rights(_ settings: JSONValue?) -> Rights {
        guard project.input != nil || project.targetName != nil, let said = Rights(settings, part: "clips") else { return Rights(licenses, commercialUse: commercialUse) }
        let use = [said.commercialUse, commercialUse].contains(.no) ? .no : said.commercialUse == .unknown ? commercialUse : said.commercialUse
        return Rights(said.licenses + licenses, commercialUse: use)
    }
}
