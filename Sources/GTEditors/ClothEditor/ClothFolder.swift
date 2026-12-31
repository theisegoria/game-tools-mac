import Foundation
import NeuralClothKit
import Synchronization

/// A cloth project at one moment. Packing reads the folder it came from, so it happens when the snapshot is written, and only once:
/// an outdated model is moved aside then, and must not be moved a second time.
public final class ClothSnapshot: Sendable {
    let folder: ClothFolder
    private let old: URL
    private let result = Mutex<(data: Data, files: SavedModels)?>(nil)

    init(_ folder: ClothFolder, over old: URL) { (self.folder, self.old) = (folder, old) }

    /// The model files that the written project has. Nil before it is written.
    var files: SavedModels? { result.withLock { $0?.files } }

    func packed() throws -> (data: Data, files: SavedModels) {
        try result.withLock {
            if let done = $0 { return done }
            let new = try folder.packed(over: old)
            $0 = new
            return new
        }
    }
}

/// What the editor holds of a `.nclothproject` folder: the project and the trained models inside it.
/// The tool's own `ModelFiles` reads and writes the models, so none is ever deleted.
struct ClothFolder: Sendable {
    var project: ClothProject
    var model: NeuralClothModel?
    /// A model that the project has outgrown.
    var outdated: NeuralClothModel?
    /// The model files in the folder as they were last read or written.
    var files = SavedModels()
    var note: String?

    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    init(_ document: StudioDocument) {
        (project, model, outdated, files) = (document.project, document.model, document.outdatedModel, document.savedModels)
    }

    init(_ url: URL) throws {
        do { project = try ClothProject.load(from: url) } catch {
            throw Problem(String(localized: "This cloth project can't be opened: \(String(describing: error))"))
        }
        let found = ModelFiles.load(from: url, for: project)
        (outdated, files) = (found.outdated, found.saved)
        if let model = found.model { (self.model, note) = StudioModel.upgraded(model) }
        // The tool's own words, from StudioModel.openProject.
        switch found.problem {
        case .unreadable(let reason):
            note = String(localized: "The trained model in \(url.lastPathComponent) couldn't be read, so the project opened without it: \(reason) The file \(ModelFiles.current) is left as it is.")
        case .doesNotFit:
            note = String(localized: "The trained model was made for another garment, so it is out of date. Its file is kept.")
        case nil: break
        }
    }

    func document(at url: URL) -> StudioDocument {
        var document = StudioDocument(url: url, project: project, model: model, source: url.lastPathComponent)
        (document.outdatedModel, document.savedModels) = (outdated, files)
        return document
    }

    func hasSameContent(as other: ClothFolder) -> Bool { project == other.project && model == other.model && outdated == other.outdated }

    // MARK: One value

    /// The folder as the tool would save it over `old`, with every file there that isn't the tool's, and the model files it then has.
    func packed(over old: URL) throws -> (data: Data, files: SavedModels) {
        let manager = FileManager.default
        let desk = manager.temporaryDirectory.appending(path: "gt-cloth-\(UUID().uuidString)", directoryHint: .isDirectory)
        try manager.createDirectory(at: desk, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: desk) }
        let folder = desk.appending(path: "Project.\(ClothProjectFormat.fileExtension)", directoryHint: .isDirectory)
        if manager.fileExists(atPath: old.path) { try manager.copyItem(at: old.resolvingSymlinksInPath(), to: folder) }
        var files = files
        do {
            try project.save(to: folder) { files = try ModelFiles.save(model: model, outdated: outdated, saved: files, in: $0) }
        } catch let error as ClothProjectError { throw Problem(error.description) }
        return (try Self.pack(folder), files)
    }

    /// The same content gives the same bytes.
    static func pack(_ folder: URL) throws -> Data {
        let manager = FileManager.default
        var list: [[Any]] = []
        for path in try manager.subpathsOfDirectory(atPath: folder.path).sorted() where !path.hasSuffix(".DS_Store") {
            let item = folder.appending(path: path), type = try manager.attributesOfItem(atPath: item.path)[.type] as? FileAttributeType
            if type == .typeDirectory { continue }
            guard type == .typeRegular else {
                throw Problem(String(localized: "\(path) in this project is a link, so the project can't be saved here. Replace the link with the file."))
            }
            list.append([path, try Data(contentsOf: item)])
        }
        return try PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0)
    }

    static func unpack(_ data: Data, to url: URL) throws {
        guard let list = try PropertyListSerialization.propertyList(from: data, format: nil) as? [[Any]] else { throw CocoaError(.fileReadCorruptFile) }
        let files = FileManager.default
        try files.createDirectory(at: url, withIntermediateDirectories: false)
        for entry in list {
            guard entry.count == 2, let path = entry[0] as? String, let content = entry[1] as? Data else { throw CocoaError(.fileReadCorruptFile) }
            let file = url.appending(path: path)
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: file, options: .withoutOverwriting)
        }
    }

    // MARK: Finished trainings

    /// The first model that was trained from exactly this project. `cloth.train` makes a copy of the project with the model inside.
    static func training(for project: ClothProject, in folders: [URL]) -> NeuralClothModel? {
        lazy var recipe = try? (training: ClothProvenance.training(project), material: ClothProvenance.digest(project.material))
        for folder in folders {
            guard let model = try? NeuralClothModel(data: Data(contentsOf: folder.appending(path: ModelFiles.current))), model.header.hasProvenance,
                  model.compatibility(with: project).isEmpty, let recipe,
                  model.header.trainingSHA256 == recipe.training, model.header.materialSHA256 == recipe.material,
                  // The model doesn't say which pins and bones it was trained with, so compare the projects too.
                  var trained = try? ClothProject.load(from: folder) else { continue }
            trained.name = project.name
            if trained == project { return model }
        }
        return nil
    }
}
