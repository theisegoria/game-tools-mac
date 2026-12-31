import ClothEditor
import FaceEditor
import Foundation
import GTCore
import GTShell
import HapticEditor
import LightEditor
import MotionEditor
import SkinEditor
import StudioEditors
import SwiftUI
import TerrainEditor
import VoxelEditor

/// An editor that keeps unsaved edits in memory. The session saves them, so the editor itself never writes the file.
@MainActor public protocol FileEditor: AnyObject {
    var view: AnyView { get }
    var isDirty: Bool { get }
    /// True only for the tab in front.
    var isActive: Bool { get set }
    var undoManager: UndoManager { get }
    var onChange: (() -> Void)? { get set }
    /// What it holds now. Quick, because the work is in writing it.
    func snapshot() throws -> any FileSnapshot
    /// This snapshot is in the file. Edits made since it was taken are still unsaved. The file may have a new name since the editor opened it.
    func markSaved(_ snapshot: any FileSnapshot, at url: URL) throws
    /// Reads the file again and drops unsaved edits.
    func reload(from url: URL) throws
    func close()
    /// The editor's own panes, for the View menu and Command-1 to Command-9.
    var panes: [String] { get }
    var pane: Int { get set }
    /// What the editor has the project make from its file, if anything.
    var product: EditorProduct? { get }
    /// Every finished product in the project. The session keeps this right.
    var results: [URL] { get set }
    /// A product made from this very file was finished while the editor is open.
    func finished(_ product: URL) throws
    /// The person asked for a new one. The session asks back, saves the file and starts the job.
    var onMake: (() -> Void)? { get set }
}
/// What an editor held at one moment.
public protocol FileSnapshot: Sendable {
    /// Writes it where nothing is yet: one file, or a folder for a kind that is a folder. Runs away from the main thread.
    func write(to url: URL) throws
}
extension FileEditor {
    public var panes: [String] { [] }
    public var pane: Int { get { 0 } set {} }
    public var product: EditorProduct? { nil }
    public var results: [URL] { get { [] } set {} }
    public func finished(_ product: URL) throws {}
    public var onMake: (() -> Void)? { get { nil } set {} }
}

/// Assets of `kind`, made by the job `command`, which takes the editor's asset in `field`.
public struct EditorProduct: Sendable {
    public let kind, command, field: String
    /// The job has choices to make, so its form opens instead of a question.
    public let hasForm: Bool
    public init(kind: String, command: String, field: String, hasForm: Bool = false) {
        self.kind = kind; self.command = command; self.field = field; self.hasForm = hasForm
    }
}

/// Which editor opens which kind of asset. A kind that is not here gets the plain viewer.
@MainActor public final class EditorCatalog {
    enum Entry {
        case file((URL) throws -> any FileEditor)
        case live((EditorContext) -> any LiveEditor)
        case view((ShellAsset, ProjectSession) -> AnyView)
    }
    private(set) var entries: [String: Entry] = [:]
    public init() {}

    /// For an editor that holds the file in memory until it is saved.
    /// `hasOwnInspector`: it shows its settings in a column of its own, so the window's inspector makes room.
    public func registerFile(kind: String, hasOwnInspector: Bool = false, make: @escaping (URL) throws -> any FileEditor) {
        entries[kind] = .file(make)
        if hasOwnInspector { ownInspector.insert(kind) }
    }
    private(set) var ownInspector: Set<String> = []
    /// For an editor that runs commands and follows the project. The session keeps one for each open asset.
    public func registerLive(kind: String, make: @escaping (EditorContext) -> any LiveEditor) { entries[kind] = .live(make) }
    /// For a plain view that needs nothing kept.
    public func register(kind: String, make: @escaping (_ asset: ShellAsset, _ session: ProjectSession) -> AnyView) { entries[kind] = .view(make) }

    /// Every editor in the app. A studio's own editor needs one line here and one at the end of this file.
    public static func standard() -> EditorCatalog {
        let catalog = EditorCatalog()
        catalog.registerLive(kind: "material") { MaterialTab($0) }
        catalog.registerLive(kind: "ntex") { TextureTab($0) }
        catalog.registerStudio(kind: "haptic", HapticEditorHost.self)
        catalog.registerStudio(kind: "terrain", TerrainEditorHost.self)
        catalog.registerStudio(kind: "light", LightEditorHost.self)
        catalog.registerStudio(kind: "skin", SkinEditorHost.self)
        catalog.registerStudio(kind: "voxel", VoxelEditorHost.self)
        catalog.registerStudio(kind: "motion", MotionEditorHost.self)
        catalog.registerStudio(kind: "face", FaceEditorHost.self)
        catalog.registerStudio(kind: "cloth", ClothEditorHost.self)
        return catalog
    }

    private func registerStudio<Host: StudioHost>(kind: String, _ host: Host.Type) {
        registerFile(kind: kind, hasOwnInspector: true) { try StudioFileEditor<Host>($0) }
    }
}

/// What the hosts of the studios' own editors have in common.
@MainActor protocol StudioHost: StudioButtons, SendableMetatype {
    associatedtype Snapshot: Sendable
    init(url: URL, undoManager: UndoManager) throws
    var url: URL { get }
    var view: AnyView { get }
    var isDirty: Bool { get }
    var isActive: Bool { get set }
    var onChange: (() -> Void)? { get set }
    func takeSnapshot() throws -> Snapshot
    nonisolated static func write(_ snapshot: Snapshot, to url: URL) throws
    func markSaved(_ snapshot: Snapshot, as newURL: URL?) throws
    func moved(to newURL: URL)
    func reload() throws
    func close()
    var panes: [String] { get }
    var pane: Int { get set }
    static var product: EditorProduct? { get }
    var results: [URL] { get set }
    func finished(_ product: URL) throws
    var onMake: (() -> Void)? { get set }
}
extension StudioHost {
    var panes: [String] { [] }
    var pane: Int { get { 0 } set {} }
    static var product: EditorProduct? { nil }
    var results: [URL] { get { [] } set {} }
    func finished(_ product: URL) throws {}
    var onMake: (() -> Void)? { get { nil } set {} }
}

/// A studio's own editor, holding one file.
final class StudioFileEditor<Host: StudioHost>: FileEditor {
    let host: Host
    let undoManager = UndoManager()

    init(_ url: URL) throws { host = try Host(url: url, undoManager: undoManager) }

    var view: AnyView { host.view }
    var isDirty: Bool { host.isDirty }
    var isActive: Bool { get { host.isActive } set { if host.isActive != newValue { host.isActive = newValue } } }
    var onChange: (() -> Void)? { get { host.onChange } set { host.onChange = newValue } }
    private struct Snapshot: FileSnapshot {
        let content: Host.Snapshot
        func write(to url: URL) throws { try Host.write(content, to: url) }
    }
    func snapshot() throws -> any FileSnapshot { Snapshot(content: try host.takeSnapshot()) }
    func markSaved(_ snapshot: any FileSnapshot, at url: URL) throws {
        if let snapshot = snapshot as? Snapshot { try host.markSaved(snapshot.content, as: url) }
    }
    func reload(from url: URL) throws {
        if url != host.url { host.moved(to: url) }
        try host.reload()
    }
    func close() { host.close() }
    var panes: [String] { host.panes }
    var pane: Int { get { host.pane } set { host.pane = newValue } }
    var product: EditorProduct? { Host.product }
    var results: [URL] { get { host.results } set { host.results = newValue } }
    func finished(_ product: URL) throws { try host.finished(product) }
    var onMake: (() -> Void)? { get { host.onMake } set { host.onMake = newValue } }
}

extension HapticEditorHost: StudioHost {
    // The names come from Haptic Composer's own text.
    var panes: [String] { ["Materials", "Rules", "Bench", "Mechanisms"].map(tr) }
    var pane: Int { get { workspace } set { workspace = newValue } }
}
extension TerrainEditorHost: StudioHost {}
extension LightEditorHost: StudioHost {
    static var product: EditorProduct? { EditorProduct(kind: "lightbake", command: "light.bake", field: "light") }
    var results: [URL] { get { bakes } set { bakes = newValue } }
    var onMake: (() -> Void)? { get { onBakeRequest } set { onBakeRequest = newValue } }
}
extension SkinEditorHost: StudioHost {
    static var product: EditorProduct? { EditorProduct(kind: "skintraining", command: "skin.train", field: "skin", hasForm: true) }
    var results: [URL] { get { trainings } set { trainings = newValue } }
    var onMake: (() -> Void)? { get { onTrainRequest } set { onTrainRequest = newValue } }
}
extension VoxelEditorHost: StudioHost {}
extension FaceEditorHost: StudioHost {}
/// Its project is a folder, and a training makes another project, with the model inside.
extension ClothEditorHost: StudioHost {
    static var product: EditorProduct? { EditorProduct(kind: "cloth", command: "cloth.train", field: "cloth", hasForm: true) }
    var results: [URL] { get { trainings } set { trainings = newValue } }
    var onMake: (() -> Void)? { get { onTrainRequest } set { onTrainRequest = newValue } }
}
extension MotionEditorHost: StudioHost {
    // The names come from Neural Motion Studio's own text.
    var panes: [String] { ["Import", "Clips", "Match", "Train", "Export"].map(tr) }
    var pane: Int { get { workspace } set { workspace = newValue } }
    static var product: EditorProduct? { EditorProduct(kind: "motionrun", command: "motion.train", field: "motion") }
    /// The report joins the project's run history, as one step to undo.
    func finished(_ product: URL) throws { try add(run: product) }
    var onMake: (() -> Void)? { get { onTrainingRequest } set { onTrainingRequest = newValue } }
}
