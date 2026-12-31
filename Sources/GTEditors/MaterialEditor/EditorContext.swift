import Foundation
import GTCore

/// Everything an editor knows about the project. The app makes a new one whenever the asset or a job changes.
public struct EditorContext {
    public let asset: Asset
    public let url: URL
    /// Files the asset is linked to, by role. "material" is what a texture was trained from.
    /// For a material, "texture" may name the newest texture trained from it.
    public let sources: [String: URL]
    public let jobs: [JobStatus]
    /// Runs a command as the person, so it is one undo step and needs no approval.
    public let run: @MainActor (String, JSONValue) async -> CommandAnswer
    /// Opens another asset, by id.
    public let open: @MainActor (String) -> Void
    /// A sentence when another program trains now.
    public let trainingWarning: () async -> String?

    public init(asset: Asset, url: URL, sources: [String: URL] = [:], jobs: [JobStatus] = [],
                run: @escaping @MainActor (String, JSONValue) async -> CommandAnswer,
                open: @escaping @MainActor (String) -> Void = { _ in }, trainingWarning: @escaping () async -> String? = { nil }) {
        self.asset = asset; self.url = url; self.sources = sources; self.jobs = jobs; self.run = run; self.open = open
        self.trainingWarning = trainingWarning
    }
}
