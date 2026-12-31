import Foundation

public struct AssetSource: Sendable, Hashable, Codable {
    public let asset: String           // asset id
    public let sha256: String          // its hash when it was used
    public let role: String            // "material"
    /// The hash of the part that counts, for a kind that has one. See `AssetKind.content`.
    public let content: String?
    public init(asset: String, sha256: String, role: String, content: String? = nil) {
        self.asset = asset; self.sha256 = sha256; self.role = role; self.content = content
    }
}

public struct Origin: Sendable, Hashable, Codable {
    public let command: String
    public let settings: JSONValue
    public let sources: [AssetSource]
    public init(command: String, settings: JSONValue, sources: [AssetSource] = []) { self.command = command; self.settings = settings; self.sources = sources }
}

public struct Asset: Sendable, Hashable, Codable, Identifiable {
    public let id: String
    public var name: String
    public var kind: String
    public var tool: String
    public var path: String            // relative to the project folder; absolute only when linked
    public var sha256: String          // folders: hash of sorted relative paths and file hashes
    public var origin: Origin?
    /// A file outside the project. The project may read it only when a person on this Mac allowed it. See `ProjectAccess.isAllowed`.
    public var isLinked: Bool { path.hasPrefix("/") }
    public init(id: String, name: String, kind: String, tool: String, path: String, sha256: String, origin: Origin?) {
        self.id = id; self.name = name; self.kind = kind; self.tool = tool; self.path = path; self.sha256 = sha256; self.origin = origin
    }

    /// How an origin file names what an export was made from. A linked file's path shows how this person's folders are called,
    /// so only the name of the file is given.
    public func originSource(sha256: String? = nil, _ more: [String: JSONValue] = [:]) -> JSONValue {
        var o = more
        o["asset"] = .string(id); o["name"] = .string(name); o["kind"] = .string(kind); o["sha256"] = .string(sha256 ?? self.sha256)
        if isLinked { o["linked"] = true; o["file"] = .string((path as NSString).lastPathComponent) }
        return .object(o)
    }
}

public enum AssetState: String, Sendable, Codable {
    case current
    case outOfDate          // a source changed since this was made
    case changedOutside     // the file no longer matches the recorded hash
    case missing
}

/// The open project. Every write is one undoable step in the project log, saved atomically.
public protocol ProjectAccess: Sendable {
    var root: URL { get }
    func assets() async -> [Asset]
    /// By id, then by exact name. Throws "asset.notFound" or "asset.ambiguous".
    func asset(_ reference: String) async throws -> Asset
    /// Throws "asset.notAllowed" for a linked file that no person on this Mac has allowed. Its content is not looked at.
    func state(of asset: Asset) async throws -> AssetState
    /// For a linked file that is not allowed, this is a path where nothing is.
    nonisolated func url(of asset: Asset) -> URL
    /// False only for a linked file that no person on this Mac has allowed.
    nonisolated func isAllowed(_ asset: Asset) -> Bool
    /// A new empty folder under .gametools/staging, on the same volume. Write there, then call `add` or `replace`.
    func stagingFolder() async throws -> URL
    /// Moves a finished file or folder into Assets/. Fails with "asset.exists" instead of replacing.
    func add(staged: URL, name: String, kind: String, tool: String, origin: Origin?, caller: Caller) async throws -> Asset
    /// Makes an asset of a file that stays where it is, outside the project, as one undoable step. Only a person may, and doing it is
    /// the agreement that the project may read this path.
    func link(_ file: URL, name: String, kind: String, tool: String, origin: Origin?, caller: Caller) async throws -> Asset
    /// Allows a link that came with the project. `file` is the path that the person saw, and must be the asset's. No step: it says something
    /// about this Mac, not about the project. An agent gets "approval.required". A dry run only checks.
    func allowLink(_ id: String, file: URL, caller: Caller, dryRun: Bool) async throws -> Asset
    /// Swaps an asset's content as one undoable step. Fails with "asset.changedOutside" if the file is not the one recorded.
    func replace(_ id: String, staged: URL, origin: Origin?, caller: Caller) async throws -> Asset
    func rename(_ id: String, to name: String, caller: Caller) async throws -> Asset
    /// Moves the asset to .gametools/removed.
    func remove(_ id: String, caller: Caller) async throws
    /// Accepts a file that another program changed.
    func acceptOutsideChange(_ id: String, caller: Caller) async throws -> Asset
    /// Oldest first. Undone steps come last and can be redone.
    func history() async -> [ProjectStep]
    /// Returns the name of the step, or nil when there is nothing to undo. A person may undo every step. Another caller may only undo
    /// one of its own, and gets "approval.required" for someone else's. Redoing is the same, and what a person undid stays undone
    /// until a person redoes it or agrees.
    func undo(by caller: Caller) async throws -> String?
    func redo(by caller: Caller) async throws -> String?
    /// Moves a staged file or folder to Exports/<profile>/. Not undoable, never replaces.
    func publishExport(staged: URL, profile: String, name: String) async throws -> [OutputFile]
    /// The same for things that belong together, such as a file and its origin file: all of them arrive or none.
    /// After a crash, the next open finishes the set or takes it back.
    func publishExport(_ items: [(staged: URL, name: String)], profile: String) async throws -> [OutputFile]
}

extension ProjectAccess {
    /// By hand.
    public func undo() async throws -> String? { try await undo(by: .hand) }
    public func redo() async throws -> String? { try await redo(by: .hand) }
}
