import Foundation
import GTCore
import NeuralClothKit

/// Neural Cloth Studio: trains cloth that follows a body. Training is a job on the GPU that waits for a person's approval.
/// A job that stops early keeps the tool's checkpoint, and cloth.train --resume goes on from it. See ClothTraining.swift.
///
/// There is one kind of asset, the tool's own project folder. The tool keeps a trained model inside it, and so does a finished job,
/// so everything here opens in the tool.
public enum ClothModule: ToolModule {
    public static let descriptor = ModuleDescriptor(
        id: toolID, name: "Neural Cloth Studio", symbol: "tshirt", accent: 0x4A40C7, toolVersion: NeuralClothMCPServer.serverVersion)

    public static let assetKinds = [
        AssetKind(id: kindID, fileExtension: ClothProjectFormat.fileExtension, isFolder: true, inspect: { facts(try ClothFile($0)) },
                  preview: { try picture(ClothFile($0), maxPixel: $1) },
                  // A finished model saved into the project, or another name, doesn't make the training out of date.
                  content: { try ClothFile($0).trainingContent() }),
    ]
    public static let commands = [create, inspect, check, set, preview, train, export]
    public static let jobRunners = [JobRunner(command: "cloth.train", run: runTraining)]

    static let kindID = "cloth"
    static let toolID = "cloth"

    static func facts(_ file: ClothFile) -> JSONValue {
        let project = file.project, held = Set(project.training.validationSequences ?? [])
        func mesh(_ m: SurfaceMesh) -> JSONValue { .object(["vertices": .int(m.vertices.count), "triangles": .int(m.triangles.count)]) }
        func motion(_ s: PoseSequence) -> JSONValue {
            .object(["name": .string(s.name), "frames": .int(s.frameCount), "framesPerSecond": ClothSettings.number(s.framesPerSecond),
                     "wind": .bool(s.wind != nil), "heldOut": .bool(held.contains(s.name))])
        }
        var model: JSONValue = .null
        if let header = file.model?.header {
            model = .object(["blendShapes": .int(header.basisSize), "dynamics": .bool(header.hasDynamics), "version": .int(Int(header.version)),
                             "drivers": .array(header.driverJoints.map(JSONValue.string))])
        }
        return .object([
            "name": .string(project.name), "joints": .int(project.skeleton.count), "body": mesh(project.body), "garment": mesh(project.garment),
            "pinned": .int(project.pinned.count), "bodyShapes": .array(project.shapes.map { .string($0.name) }), "innerLayer": .bool(project.layers != nil),
            "motions": .array(project.sequences.map(motion)), "settings": .object(ClothSettings.values(of: project)), "trained": .bool(file.model != nil), "model": model,
            "earlierModels": .array(file.earlierModels.map(JSONValue.string)),
        ])
    }

    /// The kit's errors describe themselves, but not through localizedDescription.
    static func text(_ error: any Error) -> String {
        switch error {
        case let e as CommandError: e.message
        case let e as ClothProjectError: e.description
        case let e as GLTFError: e.description
        case let e as NeuralClothTrainingError: e.description
        default: error.localizedDescription
        }
    }
}
