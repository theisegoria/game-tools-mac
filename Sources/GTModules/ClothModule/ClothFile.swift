import CryptoKit
import Foundation
import GTCore
import NeuralClothKit

/// A .nclothproject folder as the tool's own app keeps it: the project, and the trained model beside it.
struct ClothFile: Sendable {
    /// StudioModel.modelFileName in the tool.
    static let modelName = "model.nclothmodel"

    let url: URL
    let project: ClothProject
    private(set) var model: NeuralClothModel?
    /// Why the model in the folder is not used. The tool passes over such a model without a word.
    private(set) var warnings: [String] = []

    init(_ url: URL) throws {
        self.url = url
        do { project = try ClothProject.load(from: url) } catch {
            throw CommandError("cloth.unreadable", "\(url.lastPathComponent) cannot be read: \(ClothModule.text(error))",
                               next: "Check that it is a .\(ClothProjectFormat.fileExtension) folder from Neural Cloth Studio.")
        }
        let file = url.appending(path: Self.modelName)
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            let model = try NeuralClothModel(data: Data(contentsOf: file))
            try model.checkCompatible(with: project)
            self.model = model
        } catch { warnings.append("The trained model inside is not used: \(ClothModule.text(error))") }
    }

    /// Writes a changed project to a new folder, with every other file of the old one. The tool's own save does it in one step.
    /// Its editor sets the trained model aside after any change of the fabric, the network or the training, so the caller does too.
    func write(_ next: ClothProject, to folder: URL, keepsModel: Bool) throws {
        try FileManager.default.copyItem(at: url, to: folder)
        try next.save(to: folder) { staged in
            // A file that is no model at all stays where it is.
            guard !keepsModel, (try? NeuralClothModel(data: Data(contentsOf: staged.appending(path: Self.modelName)))) != nil else { return }
            try Self.setAside("outdated", in: staged)
        }
        try checkFields(in: folder)
    }

    /// The tool writes project.json anew, here and in the project of an inner layer. Throws when that dropped a field of a newer version.
    private func checkFields(in saved: URL) throws {
        let files = FileManager.default
        for name in try files.subpathsOfDirectory(atPath: url.path).sorted() where name.split(separator: "/").last == "project.json" {
            guard let new = try? Data(contentsOf: saved.appending(path: name)) else { continue }
            let trial = files.temporaryDirectory.appending(path: "gametools-\(UUID().uuidString)")
            defer { try? files.removeItem(at: trial) }
            try UnknownFields.check(Data(contentsOf: url.appending(path: name)), saved: new, tool: ClothModule.descriptor.name) { data in
                if !files.fileExists(atPath: trial.path) { try files.copyItem(at: url.appending(path: name).deletingLastPathComponent(), to: trial) }
                try data.write(to: trial.appending(path: "project.json"), options: .atomic)
                _ = try ClothProject.load(from: trial)
            }
        }
    }

    /// Puts a trained model into a project folder. One that is there already is kept as model.replaced.nclothmodel.
    static func put(_ model: Data, in folder: URL) throws {
        let file = folder.appending(path: modelName)
        if FileManager.default.fileExists(atPath: file.path) {
            if try Data(contentsOf: file) == model { return }
            try setAside("replaced", in: folder)
        }
        try model.write(to: file, options: .withoutOverwriting)
    }

    /// Renames the trained model as the tool's app does (ModelFiles in the tool): -2, -3 and so on when a name is taken. No model is ever deleted.
    private static func setAside(_ kind: String, in folder: URL) throws {
        let files = FileManager.default, file = folder.appending(path: modelName)
        for number in 1...999 {
            let target = folder.appending(path: number == 1 ? "model.\(kind).nclothmodel" : "model.\(kind)-\(number).nclothmodel")
            if !files.fileExists(atPath: target.path) { return try files.moveItem(at: file, to: target) }
            if files.contentsEqual(atPath: file.path, andPath: target.path) { return try files.removeItem(at: file) }
        }
        throw ClothProjectError.io("the project holds 999 \(kind) models; move some of them away")
    }

    /// Models that were set aside.
    var earlierModels: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter {
            ($0.hasPrefix("model.outdated") || $0.hasPrefix("model.replaced")) && $0.hasSuffix(".nclothmodel")
        }.sorted()
    }

    /// The same for two projects when training one can go on with the other: everything but the name, the step counts and the
    /// learning rate, which the tool allows to change between runs. A checkpoint knows its network, meshes and motions, but not the fabric or the pins.
    static func trainingIdentity(_ project: ClothProject) throws -> String {
        var same = project
        (same.training.staticSteps, same.training.dynamicSteps, same.training.learningRate) = (0, 0, 0)
        var hash = SHA256()
        func add<T: BitwiseCopyable>(_ values: [T]) { values.withUnsafeBytes { hash.update(bufferPointer: $0) } }
        hash.update(data: Data(try ClothProvenance.training(same).utf8))
        hash.update(data: Data(try ClothProvenance.digest(project.material).utf8))
        add(project.pinned)
        add(project.skeleton.parents)
        for mesh in [project.body, project.garment] { add(mesh.skin.joints); add(mesh.skin.weights) }
        add(project.skeleton.restLocal)
        add(project.skeleton.inverseBind)
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// All that decides what a training makes.
    func trainingContent() throws -> Data {
        let steps = project.training
        return Data("\(try Self.trainingIdentity(project)) \(steps.staticSteps) \(steps.dynamicSteps) \(steps.learningRate)".utf8)
    }

    static func size(of folder: URL) -> Int {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        var total = 0
        while let file = files?.nextObject() as? URL { total += (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        return total
    }
}
