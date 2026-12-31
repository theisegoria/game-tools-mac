import FaceAnimationStudioKit
import Foundation
import GTCore
import HapticComposerKit
import NeuralLightStudioKit
import NeuralMotionStudioKit
import NeuralSkinStudioKit
import TerrainStudioKit
import VoxelOctreeBakerKit

/// The ticket as a game reads it. Every kit has the same type under its own name.
struct LinkTicket: Codable, Sendable, Equatable {
    let format: String
    let schemaVersion: Int
    let seq: UInt64
    let tool, toolVersion, assetKind, assetId, path: String
    let bytes: Int
    let crc32: UInt32
    let formatVersion: Int
    let authority: String

    init(_ kitTicket: some Encodable) throws { self = try JSONDecoder().decode(Self.self, from: JSONEncoder().encode(kitTicket)) }

    var facts: [String: JSONValue] {
        ["id": .string(assetId), "kind": .string(assetKind), "tool": .string(tool), "formatVersion": .int(formatVersion), "bytes": .int(bytes),
         "crc32": .int(Int(crc32)), "authority": .string(authority)]
    }
}

/// How one kind of asset goes to a game. Each entry does what the tool's own Send to Game does, with the tool's own code.
struct LinkSender: Sendable {
    /// A project that asks for learned weights, which only a finished training has.
    enum Unfinished: Error { case learned }

    /// The names the link itself uses. The first is what the tool sends unless told otherwise.
    let formats: [String]
    /// Gives the file or folder to send: the asset itself, a file inside it, or an export in the given new folder.
    let prepare: @Sendable (_ asset: URL, _ format: String, _ scratch: URL) throws -> URL
    let deliver: @Sendable (_ file: URL, _ channel: String, _ id: String, _ scatter: Bool, _ root: URL?) throws -> LinkTicket
    /// Whether a dry run can prepare it too. An agent must have its answer within 30 seconds.
    var isQuick: @Sendable (_ asset: URL) throws -> Bool = { _ in true }

    /// The only kind that the link marks as a change to the simulation.
    static let changesPlay = "terrain_bundle", scatter = "terrain_scatter"

    // The files a game loads, inside a finished run. LinkModuleTests compares these with the modules that write them.
    static let skinModel = "Skin.nskinmodel", motionModel = "Model.nmotion", lightFields = ["Field.nlight", "States/States.nlight"]

    /// Projects whose tool sends a trained or baked result, with the kind that holds it and the command that makes it.
    static let results: [String: (kind: String, command: String)] = [
        "light": ("lightbake", "light.bake"), "skin": ("skintraining", "skin.train"), "voxel": ("voxelbake", "voxel.bake"), "motion": ("motionrun", "motion.train"),
    ]

    static let formats = all.values.flatMap(\.formats).reduce(into: Set<String>()) { $0.insert($1) }.sorted()

    static let all: [String: LinkSender] = [
        // The rules file is what a game reads. The link leaves out its undo history.
        "haptic": LinkSender(formats: ["hapticrules"], prepare: { asset, _, _ in asset }, deliver: { file, channel, id, _, root in
            try LinkTicket(HapticComposerKit.StudioLink.send(file, channel: channel, id: id, tool: HapticComposerKit.Studio.cli, root: root))
        }),
        "terrain": LinkSender(formats: [changesPlay, scatter], prepare: { asset, _, scratch in
            let folder = scratch.appending(path: "snapshot.\(TerrainStudioKit.Engine.outputExtension)", directoryHint: .notDirectory)
            try TerrainStudioKit.Engine.export(TerrainStudioKit.Project.read(Data(contentsOf: asset)), to: folder)
            return folder
        }, deliver: { file, channel, id, scatter, root in
            try LinkTicket(TerrainStudioKit.StudioLink.send(file, channel: channel, id: id, tool: TerrainStudioKit.Studio.cli, scatter: scatter, root: root))
        }, isQuick: { asset in
            // 1025 samples a side took 24 seconds in a debug build, and 2049 took 84.
            try TerrainStudioKit.Project.read(Data(contentsOf: asset)).samplesPerSide <= 513
        }),
        "lightbake": LinkSender(formats: ["nlight"], prepare: { asset, _, _ in
            guard let file = lightFields.map({ asset.appending(path: $0) }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
                throw CommandError("link.noField", "\(asset.lastPathComponent) is a door study, which has no single light field for a game.", next: "Send a bake of the whole room.")
            }
            return file
        }, deliver: { file, channel, id, _, root in
            try LinkTicket(NeuralLightStudioKit.StudioLink.send(file, channel: channel, id: id, tool: NeuralLightStudioKit.Studio.cli, root: root))
        }),
        "skintraining": LinkSender(formats: ["nskinmodel"], prepare: { asset, _, _ in asset.appending(path: skinModel) }, deliver: { file, channel, id, _, root in
            try LinkTicket(NeuralSkinStudioKit.StudioLink.send(file, channel: channel, id: id, tool: NeuralSkinStudioKit.Studio.cli, root: root))
        }),
        "voxelbake": LinkSender(formats: ["svo"], prepare: { asset, _, _ in asset }, deliver: { file, channel, id, _, root in
            try LinkTicket(VoxelOctreeBakerKit.StudioLink.send(file, channel: channel, id: id, tool: VoxelOctreeBakerKit.Studio.cli, root: root))
        }),
        // The motion database needs no training.
        "motion": LinkSender(formats: ["nmotion"], prepare: { asset, _, scratch in
            let project = try NeuralMotionStudioKit.Project.read(Data(contentsOf: asset)).withoutHistory
            guard project["learned"] <= 0.5 else { throw Unfinished.learned }
            let file = scratch.appending(path: "snapshot.\(NeuralMotionStudioKit.Engine.outputExtension)")
            try NeuralMotionStudioKit.Engine.exportChoice(project, name: "Model", to: file, session: MotionCache())
            return file
        }, deliver: sendMotion),
        "motionrun": LinkSender(formats: ["nmotion"], prepare: { asset, _, _ in asset.appending(path: motionModel) }, deliver: sendMotion),
        "face": LinkSender(formats: ["facetrack", "facestyle"], prepare: { asset, format, scratch in
            let project = try FaceAnimationStudioKit.Project.read(Data(contentsOf: asset)), file = scratch.appending(path: "snapshot.\(format)")
            if format == "facestyle" { try FaceStyle(project: project).save(to: file) } else { try FaceAnimationStudioKit.Engine.export(project, to: file) }
            return file
        }, deliver: { file, channel, id, _, root in
            try LinkTicket(FaceAnimationStudioKit.StudioLink.send(file, channel: channel, id: id, tool: FaceAnimationStudioKit.Studio.cli, root: root))
        }),
    ]

    private static let sendMotion: @Sendable (URL, String, String, Bool, URL?) throws -> LinkTicket = { file, channel, id, _, root in
        try LinkTicket(NeuralMotionStudioKit.StudioLink.send(file, channel: channel, id: id, tool: NeuralMotionStudioKit.Studio.cli, root: root))
    }
}
