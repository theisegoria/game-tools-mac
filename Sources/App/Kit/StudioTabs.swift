import GTCore
import StudioEditors
import SwiftUI

/// An editor that changes the project only by running commands. It is told whenever the project or a job changes.
@MainActor public protocol LiveEditor: AnyObject {
    var view: AnyView { get }
    /// Form sections for the inspector.
    var settings: AnyView? { get }
    /// Ids of tools that can make something from this asset.
    var makers: [String] { get }
    func maker(_ tool: String) -> AnyView?
    func update(_ context: EditorContext)
    /// An edit has not become a command yet.
    var isWaiting: Bool { get }
    /// Runs a command for an edit that is still waiting. Called before the tab or the project closes, and before an undo.
    /// Returns why it could not be saved, or nil.
    func flush() async -> CommandError?
    /// The tab or the project is closed. Stops work that nobody will see.
    func close()
}

extension LiveEditor {
    public var settings: AnyView? { nil }
    public var makers: [String] { [] }
    public func maker(_ tool: String) -> AnyView? { nil }
    public var isWaiting: Bool { false }
    public func close() {}
}

/// A material, and training a texture from it.
final class MaterialTab: LiveEditor {
    let material: MaterialSession
    private var texture: TextureSession?
    private var context: EditorContext

    init(_ context: EditorContext, opensAdvanced: Bool = UserDefaults.standard.bool(forKey: FormDefaults.Key.advanced)) {
        self.context = context; material = MaterialSession(context)
        material.advanced = opensAdvanced
    }

    var view: AnyView { AnyView(MaterialEditor(session: material)) }
    var settings: AnyView? { AnyView(MaterialRecipeSections(session: material)) }
    var makers: [String] { ["texture"] }
    func maker(_ tool: String) -> AnyView? {
        guard tool == "texture" else { return nil }
        // Made on first use, because it reads the maps.
        let session = texture ?? TextureSession(context)
        texture = session
        return AnyView(TextureEditor(session: session))
    }
    func update(_ context: EditorContext) { self.context = context; material.update(context); texture?.update(context) }
    var isWaiting: Bool { material.hasUnsavedEdit }
    func flush() async -> CommandError? { isWaiting ? await material.flush() : nil }
    func close() { material.close(); texture?.close() }
}

final class TextureTab: LiveEditor {
    private let session: TextureSession
    init(_ context: EditorContext) { session = TextureSession(context) }
    var view: AnyView { AnyView(TextureEditor(session: session)) }
    func update(_ context: EditorContext) { session.update(context) }
    func flush() async -> CommandError? { nil }
    func close() { session.close() }
}
