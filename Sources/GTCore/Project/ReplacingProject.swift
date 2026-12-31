import Foundation

/// A project that can swap an asset's content only while it is still the one that the caller knows.
public protocol ReplacingProject: ProjectAccess {
    /// `replace`, as one undoable step. Fails with "asset.changedMeanwhile" when the asset's recorded hash is not `expected` any more,
    /// and as `replace` does when the file on disk is another one. Nothing is overwritten then.
    func replace(_ id: String, ifStill expected: String, staged: URL, origin: Origin?, caller: Caller) async throws -> Asset
}

extension ProjectStore: ReplacingProject {
    /// Without a pause between the check and the step, so nothing can come in between.
    public func replace(_ id: String, ifStill expected: String, staged: URL, origin: Origin?, caller: Caller) throws -> Asset {
        try ready()
        let now = try record(id).asset
        guard now.sha256 == expected else {
            throw CommandError("asset.changedMeanwhile", "\(now.name) has changed since its rebuild was asked for.", next: "Nothing was overwritten. Rebuild it again.")
        }
        return try replace(id, staged: staged, origin: origin, caller: caller)
    }

    /// False after `close`.
    public var isOpen: Bool { lock != nil }
}
