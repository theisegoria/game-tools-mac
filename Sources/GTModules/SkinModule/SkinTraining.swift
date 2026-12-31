import Foundation
import StudioKit

// Compiled into SkinModule and SkinEditor, so both read a finished training run with the same code.

/// A finished `skin.train`: a folder with the tool's own output files and the exact project they were trained from.
///
///     Training.json          what was asked for
///     Project.nskinproject   the project, with this run in its run history as the tool records it
///     Skin.nskinmodel        what the tool's Skin model export writes
///     Morph.gltf, Morph.glb  what its Animated glTF and Animated GLB exports write
///     Elastic/               what its Model with elastic contacts export writes, when asked for
///     Cloth/                 what its Corrected body cache export writes, when asked for
struct SkinTraining: Sendable {
    struct Manifest: Codable, Sendable, Equatable {
        static let format = "gametools.skintraining"
        var format = Self.format
        var schemaVersion = 1
        var toolVersion = Studio.version
        var elastic = false
        var cloth = false
    }

    static let fileExtension = "nskintraining"
    static let manifestName = "Training.json", projectName = "Project.nskinproject"
    /// Each export: its name in the tool, its place in the folder, and what the tool's save panel adds to the project's name.
    static let exports: [String: (tool: String, path: String, ending: String)] = [
        "nskinmodel": ("Model", "Skin.nskinmodel", ".nskinmodel"), "elastic": ("Elastic", "Elastic", " Elastic Skin"),
        "gltf": ("Morph", "Morph.gltf", ".gltf"), "glb": ("GLB", "Morph.glb", ".glb"), "cloth": ("Cloth", "Cloth", " Surface cache"),
    ]

    let url: URL
    let manifest: Manifest
    let project: Project

    init(_ url: URL) throws {
        self.url = url
        manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url.appending(path: Self.manifestName)))
        guard manifest.format == Manifest.format, manifest.schemaVersion == 1 else { throw StudioError("This training was made by another version.") }
        project = try Project.read(Data(contentsOf: url.appending(path: Self.projectName)))
        guard project.history.first?.state == .completed else { throw StudioError("This training is not finished.") }
    }

    /// The run as the tool records it: settings, measurements and evaluation.
    var record: TrainingRecord { project.history[0] }

    /// nil when this training was made without it.
    func file(_ format: String) -> URL? {
        guard let path = Self.exports[format]?.path else { return nil }
        let file = url.appending(path: path)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// The first pose of the learned animation, at the largest bend. Read from the GLB, because the tool has no reader for its own models.
    func learnedPose() throws -> (points: [SIMD3<Float>], triangles: [SIMD3<Int>]) {
        struct Scene: Decodable {
            struct Shape: Decodable {
                struct Primitive: Decodable { let attributes: [String: Int]; let indices: Int; let targets: [[String: Int]] }
                let primitives: [Primitive]
            }
            struct Accessor: Decodable { let bufferView, count: Int }
            struct View: Decodable { let byteOffset, byteLength: Int }
            let meshes: [Shape], accessors: [Accessor], bufferViews: [View]
        }
        let damaged = StudioError("The learned animation is damaged.")
        guard let file = file("glb") else { throw damaged }
        let data = try Data(contentsOf: file)
        func word(_ at: Int) throws -> UInt32 {
            guard at >= 0, at + 4 <= data.count else { throw damaged }
            return data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt32.self)) }
        }
        let length = Int(try word(12)), start = 28 + length
        guard start <= data.count, let scene = try? JSONDecoder().decode(Scene.self, from: data[20..<20 + length]),
              let shape = scene.meshes.first?.primitives.first, let position = shape.attributes["POSITION"], let bent = shape.targets.first?["POSITION"] else {
            throw damaged
        }
        func words(_ accessor: Int) throws -> [UInt32] {
            guard scene.accessors.indices.contains(accessor), scene.bufferViews.indices.contains(scene.accessors[accessor].bufferView) else { throw damaged }
            let view = scene.bufferViews[scene.accessors[accessor].bufferView]
            guard view.byteOffset >= 0, view.byteLength >= 0, view.byteLength <= data.count - start - view.byteOffset else { throw damaged }
            return try stride(from: 0, to: view.byteLength - 3, by: 4).map { try word(start + view.byteOffset + $0) }
        }
        let rest = try words(position).map(Float.init(bitPattern:)), delta = try words(bent).map(Float.init(bitPattern:)), corners = try words(shape.indices).map(Int.init)
        guard rest.count == delta.count, rest.count >= 9 else { throw damaged }
        let points = stride(from: 0, to: rest.count - 2, by: 3).map { SIMD3(rest[$0] + delta[$0], rest[$0 + 1] + delta[$0 + 1], rest[$0 + 2] + delta[$0 + 2]) }
        guard corners.allSatisfy({ $0 < points.count }) else { throw damaged }
        return (points, stride(from: 0, to: corners.count - 2, by: 3).map { SIMD3(corners[$0], corners[$0 + 1], corners[$0 + 2]) })
    }

    // MARK: Which project it belongs to

    /// Settings that only change what the editor shows, and contacts, which training and its exports leave out.
    private static let viewOnly: Set<String> = [
        "painting", "brushSize", "brushGain", "showLattice", "showRigid", "showHandles", "overlay", "slice", "sliceAxis", "shoulder", "exaggerate",
        "static", "temporal", "probe", "probeX", "probeY", "probeZ", "probeRadius",
    ]
    /// What the tool uses for a setting that is not in the file, where that is not 0.
    static let initial: [String: Double] = ["gradient": 0.75, "maxAngle": 135, "stationaryGain": 1, "hingeGain": 1, "movingGain": 1]

    static func trainingKey(_ project: Project) -> Project {
        var key = project.withoutHistory
        key.clearColliders()
        key.name = ""
        key.inputName = nil
        let controls = Set(Engine.controls.map(\.key))
        key.values = key.values.filter { !viewOnly.contains($0.key) && (controls.contains($0.key) || $0.value != initial[$0.key] ?? 0) }
        for control in Engine.controls { key[control.key] = project[control.key] }
        return key
    }

    /// Whether training `project` again would give these files.
    func fits(_ project: Project) -> Bool { Self.trainingKey(self.project) == Self.trainingKey(project) }
}
