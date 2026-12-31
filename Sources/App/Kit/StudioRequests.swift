import FaceEditor
import Foundation
import GTCore
import GTShell
import HapticEditor
import LightEditor
import MotionEditor
import SkinEditor
import TerrainEditor
import VoxelEditor

/// What a studio's own buttons ask the app to do, so that they follow the app's rules and not the tool's.
@MainActor protocol StudioButtons: AnyObject {
    /// Send to Game in the studio's toolbar.
    var onSend: (() -> Void)? { get set }
    var sendHelp: (() -> String)? { get set }
    /// An export for a game, with the fields of the tool's export command that the studio knows. `product` is the path of the finished product it shows.
    var onExport: (([String: String]) -> Void)? { get set }
    var onHistoryCut: (() -> Void)? { get set }
}

/// A studio's snapshot that can tell which fields of the file the tool doesn't know. Neural Cloth's project is a folder and has no such check.
protocol StudioSnapshot: Sendable {
    /// Right only before the first edit.
    func unknownFields(_ find: (_ file: Data, _ saved: Data, _ reads: (Data) throws -> Void) throws -> [String]) throws -> [String]
}
extension HapticEditor.EditorSnapshot: StudioSnapshot {}
extension TerrainEditor.EditorSnapshot: StudioSnapshot {}
extension LightEditor.EditorSnapshot: StudioSnapshot {}
extension SkinEditor.EditorSnapshot: StudioSnapshot {}
extension VoxelEditor.EditorSnapshot: StudioSnapshot {}
extension MotionEditor.EditorSnapshot: StudioSnapshot {}
extension FaceEditor.EditorSnapshot: StudioSnapshot {}

/// The part of a studio's editor that the session connects.
@MainActor protocol StudioRequests: AnyObject {
    var buttons: any StudioButtons { get }
    func unknownFields() async -> [String]
}
extension StudioFileEditor: StudioRequests {
    var buttons: any StudioButtons { host }
    func unknownFields() async -> [String] {
        guard let snapshot = try? host.takeSnapshot() as? any StudioSnapshot else { return [] }
        // Every field that seems unknown is tried on its own, so a large project takes a moment.
        return await Task.detached(priority: .utility) { (try? snapshot.unknownFields(UnknownFields.paths)) ?? [] }.value
    }
}

/// What a tool finishes in a job, where a game gets that and not the project.
struct GameProduct {
    let kind, command: String
    let isTraining: Bool

    /// By the kind of the project. The command's field for the project has the name of that kind.
    static let all = ["light": GameProduct(kind: "lightbake", command: "light.bake", isTraining: false),
                      "voxel": GameProduct(kind: "voxelbake", command: "voxel.bake", isTraining: false),
                      "skin": GameProduct(kind: "skintraining", command: "skin.train", isTraining: true),
                      "motion": GameProduct(kind: "motionrun", command: "motion.train", isTraining: true)]

    /// Nil when the export command takes the project itself.
    static func needed(for kind: String, format: String?) -> GameProduct? {
        switch (kind, format) {
        case ("skin", "obj"): nil
        case ("motion", let format) where format != "networks": nil
        default: all[kind]
        }
    }
}

extension ProjectSession {
    /// Called once for each studio's editor, when it opens.
    func connectStudio(_ editor: any FileEditor, for id: String) {
        guard let studio = editor as? any StudioRequests, let asset = records[id] else { return }
        let buttons = studio.buttons
        buttons.onExport = { [weak self] in self?.exportFromStudio(id, $0) }
        buttons.onHistoryCut = { [weak self] in
            guard let self else { return }
            let tool = model.style(asset.tool).name
            addEvent(String(localized: "\(name(of: id)): the history that \(tool) keeps in the file is full. Its oldest steps are dropped from now on."), command: "asset.save", caller: .hand)
        }
        if model.forGames.contains(asset.kind) {
            buttons.onSend = { [weak self] in self?.perform(.sendToGame(id)) }
            buttons.sendHelp = { String(localized: "Saves your edits and sends this to the game") }
        } else if let product = GameProduct.all[asset.kind], model.forGames.contains(product.kind) {
            buttons.onSend = { [weak self] in self?.sendNewest(product, of: id) }
            buttons.sendHelp = { [weak self] in
                guard self?.products(product, of: id).isEmpty == false else {
                    return product.isTraining ? String(localized: "A game gets the training, and there is none yet. This opens the form for one.")
                        : String(localized: "A game gets the bake, and there is none yet. This opens the form for one.")
                }
                return product.isTraining ? String(localized: "Sends the newest training to the game") : String(localized: "Sends the newest bake to the game")
            }
        }
        Task { [weak self] in
            let fields = await studio.unknownFields()
            guard let self, !fields.isEmpty, editors[id]?.editor === editor else { return }
            tellOfUnknownFields(fields, in: id, tool: model.style(asset.tool).name)
        }
    }

    private func tellOfUnknownFields(_ fields: [String], in id: String, tool: String) {
        let names = fields.prefix(8).joined(separator: ", ") + (fields.count > 8 ? " …" : "")
        tell(String(localized: "A newer version of \(tool) wrote \(name(of: id))"),
             String(localized: "This version doesn't know these fields: \(names). When you save here, they are dropped. The project keeps the earlier version."))
    }

    // MARK: Finished products

    private func products(_ product: GameProduct, of id: String) -> [ShellAsset] {
        model.assets.filter { $0.kind == product.kind && $0.sources.contains(id) && $0.state != .missing }
    }

    /// One that fits the project comes before every older one. Between two that do, the one that joined the project last.
    private func newest(_ product: GameProduct, of id: String) -> ShellAsset? {
        func date(_ asset: ShellAsset) -> Date {
            url(ofAsset: asset.id).flatMap { try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate } ?? .distantPast
        }
        return products(product, of: id).map { ($0, date($0)) }.max {
            ($0.0.state == .outOfDate ? 0 : 1, $0.1, $0.0.id) < ($1.0.state == .outOfDate ? 0 : 1, $1.1, $1.0.id)
        }?.0
    }

    /// Goes on with the newest product. Asks first when it is older than the edits, and offers the form for a new one when there is none.
    private func withNewest(_ product: GameProduct, of id: String, _ use: @escaping (String) -> Void) {
        let make = Question.Choice("make", product.isTraining ? String(localized: "Train…") : String(localized: "Bake…")) { [weak self] in
            Task {
                guard let self, await self.save(id) else { return }
                self.openForm(product.command, preset: [self.records[id]?.kind ?? "": .string(id)])
            }
        }
        guard let newest = newest(product, of: id) else {
            return ask(Question(title: product.isTraining ? String(localized: "There is no training yet") : String(localized: "There is no bake yet"),
                                message: product.isTraining ? String(localized: "A game gets the finished training and not the project.") : String(localized: "A game gets the finished bake and not the project."),
                                choices: [make, Question.cancel()]))
        }
        guard newest.state == .outOfDate || unsaved.contains(id) else { return use(newest.id) }
        ask(Question(title: String(localized: "Use \(newest.name)?"), message: String(localized: "It was made before your last edits."),
                     choices: [.init("use", String(localized: "Use It")) { use(newest.id) }, make, Question.cancel()]))
    }

    private func sendNewest(_ product: GameProduct, of id: String) {
        withNewest(product, of: id) { [weak self] in self?.perform(.sendToGame($0)) }
    }

    // MARK: Export

    /// Opens the form of the tool's export command, filled in with what the person chose in the studio.
    private func exportFromStudio(_ id: String, _ values: [String: String]) {
        guard let asset = records[id], let command = environment.registry.command("\(asset.tool).export"),
              let source = command.input.fields.first(where: { $0.position == 0 }) else { return }
        var preset: [String: JSONValue] = [:]
        for field in command.input.fields {
            guard let value = values[field.name] else { continue }
            if case .bool = field.kind { preset[field.name] = .bool(value == "true") } else { preset[field.name] = .string(value) }
        }
        let open = { [weak self] (made: String) in
            preset[source.name] = .string(made)
            // A studio's sheet may have asked. Only one sheet fits at a time.
            self?.afterSheet { self?.openForm(command.name, preset: preset) }
        }
        guard let product = GameProduct.needed(for: asset.kind, format: values["format"]) else {
            // The command reads the file.
            Task { if await save(id) { open(id) } }
            return
        }
        // The studio shows this one, and it fits the project as it is now.
        if let path = values["product"], let shown = products(product, of: id).first(where: { url(ofAsset: $0.id)?.standardizedFileURL.path == URL(filePath: path).standardizedFileURL.path }) {
            return open(shown.id)
        }
        withNewest(product, of: id, open)
    }

    /// File > Export starts with the asset in front.
    func openExport() {
        guard let front = model.asset(model.active) else { return openForm("project.export") }
        // The list is typed with commas, and two assets may share a name.
        let isPlain = !front.name.contains(",") && model.assets.filter { $0.name == front.name }.count == 1
        openForm("project.export", preset: ["assets": .string(isPlain ? front.name : front.id)])
    }

    // MARK: Another training

    /// A sentence for the person when one of the separate tools trains now, or may. Reading the processes takes some milliseconds, so not on the main actor.
    nonisolated static func trainingWarning() async -> String? {
        await Task.detached(priority: .userInitiated) { OtherTraining.warning() }.value.map(tr)
    }
}
