import Foundation

/// One asset as project.json holds it. `linked` marks a file outside the project, the only case where the path is absolute.
struct AssetRecord: Codable, Hashable {
    var asset: Asset
    var linked: Bool

    private enum Keys: String, CodingKey { case linked }
    init(_ asset: Asset, linked: Bool = false) { self.asset = asset; self.linked = linked }
    init(from decoder: any Decoder) throws {
        asset = try Asset(from: decoder)
        linked = try decoder.container(keyedBy: Keys.self).decodeIfPresent(Bool.self, forKey: .linked) ?? false
    }
    func encode(to encoder: any Encoder) throws {
        try asset.encode(to: encoder)
        if linked { var c = encoder.container(keyedBy: Keys.self); try c.encode(true, forKey: .linked) }
    }
}

struct Manifest {
    static let format = "gametools.project"
    static let version = 1

    var projectID: String
    var assets: [String: AssetRecord] = [:]
    var settings: JSONValue = .object([:])
    /// Top-level keys this version doesn't know. Kept as they are.
    var other: [String: JSONValue] = [:]

    /// The same content always gives the same bytes: sorted keys, assets sorted by id, no dates.
    func data() throws -> Data {
        var top = other
        top["format"] = .string(Self.format)
        top["schemaVersion"] = .int(Self.version)
        top["id"] = .string(projectID)
        top["settings"] = settings
        top["assets"] = .array(try assets.values.sorted { $0.asset.id < $1.asset.id }.map { try JSONValue(encoding: $0) })
        return try JSONValue.object(top).data(pretty: true) + Data("\n".utf8)
    }

    init(projectID: String) { self.projectID = projectID }

    init(_ data: Data) throws {
        func bad(_ why: String) -> CommandError {
            CommandError("project.unreadable", "project.json can't be read: \(why)", next: "Fix it or restore it from Git.")
        }
        guard case .object(var top)? = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw bad("it is not a JSON object.") }
        guard top.removeValue(forKey: "format")?.stringValue == Self.format else { throw bad("it is not a Game Tools project.") }
        guard let version = top.removeValue(forKey: "schemaVersion")?.intValue, version >= 1 else { throw bad("it has no schema version.") }
        guard version <= Self.version else {
            throw CommandError("project.newerVersion", "This project was made by a newer version of Game Tools.", next: "Update Game Tools.")
        }
        guard let id = top.removeValue(forKey: "id")?.stringValue, !id.isEmpty else { throw bad("it has no project id.") }
        projectID = id
        settings = top.removeValue(forKey: "settings") ?? .object([:])
        let list = top.removeValue(forKey: "assets") ?? .array([])
        other = top
        guard let records = try? JSONDecoder().decode([AssetRecord].self, from: list.data()) else { throw bad("an asset is incomplete.") }
        var paths = Set<String>()
        for record in records {
            try ProjectPath.check(record)
            guard !record.asset.id.isEmpty, assets.updateValue(record, forKey: record.asset.id) == nil else { throw bad("two assets have the id \(record.asset.id).") }
            guard paths.insert(ProjectPath.key(record.asset.path)).inserted else { throw bad("two assets use \(record.asset.path).") }
        }
    }
}

struct Step: Codable, Hashable {
    enum Kind: String, Codable { case add, replace, rename, remove, accept }
    let id: String
    let kind: Kind
    let name: String
    let caller: Caller
    var before: AssetRecord?
    var after: AssetRecord?
    /// Hash of the content kept in .gametools/removed when this step is done (replace, remove).
    var keptHash: String?
    /// Who undid it, while it is undone. Missing in logs from before this was noted, which counts as a person.
    var undoneBy: Caller?
    /// How the content that is kept for this step looked when it was put away. nil when none is kept, and in older logs.
    var kept: Disk.Stamp?

    var assetID: String { (after ?? before)?.asset.id ?? "" }
    var displayName: String {
        switch caller { case .hand: name; case .agent: name + " (agent)"; case .cli: name + " (command line)" }
    }
    /// Where the previous content waits while the step is done.
    var oldPath: String { ".gametools/removed/\(id)-old" }
    /// Where the added content waits while the step is undone.
    var newPath: String { ".gametools/removed/\(id)-new" }
}

struct StepLog: Codable {
    var format = "gametools.log"
    var schemaVersion = 1
    /// Steps before this index are done, the rest are undone.
    var position = 0
    var steps: [Step] = []

    func check() throws {
        guard format == "gametools.log", schemaVersion == 1, (0...steps.count).contains(position) else { throw CommandError("project.logUnreadable", "The project log can't be read.") }
        for step in steps {
            guard UUID(uuidString: step.id) != nil, step.before != nil || step.after != nil else { throw ProjectPath.unsafe(step.id) }
            if let r = step.before { try ProjectPath.check(r) }
            if let r = step.after { try ProjectPath.check(r) }
        }
    }
}

struct Move: Codable, Hashable {
    let from: String, to: String
    /// The content that must arrive at `to`, for a move that takes an asset's content away. Another program may write it until the
    /// very moment it moves, so this is checked afterwards.
    var hash: String?
    /// For an exchange: what is at `from` goes into this place, and what was there goes to `to`. The place is never empty.
    var through: String?
    /// The hash of what goes into that place.
    var placed: String?
}

/// Written before anything is touched. Once it is on disk the step will happen, even after a crash.
struct Journal: Codable {
    var format = "gametools.journal"
    var schemaVersion = 1
    let moves: [Move]
    /// The new project.json and log. All three are nil for an export, which changes neither.
    var manifest: String?
    var log: String?
    /// The project.json this step started from, to notice an edit from outside.
    var previousManifest: String?
    /// Only for an export: the hash of what each move carries, so that recovery never mistakes someone else's file for ours.
    var exported: [String]?

    /// Version 2 has moves that check what they moved. Version 1 is still finished the way it was begun.
    init(moves: [Move], manifest: String? = nil, log: String? = nil, previousManifest: String? = nil, exported: [String]? = nil) {
        schemaVersion = moves.contains { $0.hash != nil } ? 2 : 1
        self.moves = moves; self.manifest = manifest; self.log = log; self.previousManifest = previousManifest; self.exported = exported
    }

    func check() throws {
        guard format == "gametools.journal", (1...2).contains(schemaVersion) else { throw CommandError("project.newerVersion", "An unfinished save was made by another version of Game Tools.", next: "Open the project with that version once.") }
        if let exported {
            guard manifest == nil, log == nil, previousManifest == nil, exported.count == moves.count else { throw Self.unreadable }
            for move in moves {
                guard move.hash == nil, move.through == nil, ProjectPath.isStaged(move.from), ProjectPath.isPlain(move.to), move.to.hasPrefix("Exports/") else { throw ProjectPath.unsafe(move.from) }
            }
            return
        }
        guard manifest != nil, log != nil, previousManifest != nil else { throw Self.unreadable }
        for move in moves {
            guard ProjectPath.isPlain(move.from), ProjectPath.isPlain(move.to),
                  move.from.hasPrefix("Assets/") || ProjectPath.isStaged(move.from) || move.from.hasPrefix(".gametools/removed/"),
                  move.to.hasPrefix("Assets/") || move.to.hasPrefix(".gametools/removed/") else { throw ProjectPath.unsafe(move.from) }
            guard move.hash != nil || move.through != nil else { continue }
            guard move.hash != nil, move.to.hasPrefix(".gametools/removed/") else { throw Self.unreadable }
            if let place = move.through {
                guard ProjectPath.isPlain(place), place.hasPrefix("Assets/"), !move.from.hasPrefix("Assets/") else { throw ProjectPath.unsafe(place) }
                guard move.placed != nil else { throw Self.unreadable }
            } else if !move.from.hasPrefix("Assets/") { throw Self.unreadable }
        }
    }
}

extension Journal {
    static var unreadable: CommandError {
        CommandError("project.journalUnreadable", "An unfinished save can't be read.", next: "Move .gametools/journal.json away, then check the assets.")
    }
}

/// One line of the project history, for menus and lists.
public struct ProjectStep: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let caller: Caller
    /// Who undid it. nil while it is done.
    public let undoneBy: Caller?
    public var isUndone: Bool { undoneBy != nil }

    init(_ step: Step, isUndone: Bool) {
        id = step.id; name = step.displayName; caller = step.caller
        undoneBy = isUndone ? step.undoneBy ?? .hand : nil
    }

    /// Whether this caller may undo it, or redo it once undone, without asking a person. What someone else did, or took back,
    /// is not turned round in passing.
    func isFree(for asking: Caller) -> Bool { asking == .hand || caller == asking && (undoneBy ?? asking) == asking }
}

/// Paths and names. Everything read from a file is untrusted.
enum ProjectPath {
    static func unsafe(_ path: String) -> CommandError {
        CommandError("project.unsafePath", "This path leaves the project: \(path)", next: "Correct it in project.json.")
    }

    /// Relative, with no empty, "." or ".." parts.
    static func isPlain(_ path: String) -> Bool {
        !path.utf8.contains(0) && path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && !$0.elementsEqual(".".utf8) && !$0.elementsEqual("..".utf8) }
    }

    static func isStaged(_ path: String) -> Bool {
        isPlain(path) && (path.hasPrefix(".gametools/staging/") || path.hasPrefix(".gametools/jobs/"))
    }

    static func check(_ record: AssetRecord) throws {
        let path = record.asset.path
        if record.linked {
            guard path.hasPrefix("/"), isPlain(String(path.dropFirst())) else { throw unsafe(path) }
        } else {
            guard path.hasPrefix("Assets/"), isPlain(path) else { throw unsafe(path) }
        }
    }

    /// Two names with the same key can't live in one folder, whatever the volume's own rules are.
    static func key(_ name: String) -> String {
        name.decomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping
    }

    /// Checks a name and returns it in the form that is stored.
    static func cleanName(_ given: String, extension ext: String = "") throws -> (name: String, file: String) {
        let name = given.precomposedStringWithCanonicalMapping
        func bad(_ why: String) -> CommandError { CommandError("usage.badName", "\"\(given.prefix(60))\" can't be used as a name: \(why)", next: "Choose another name.") }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw bad("it is empty.") }
        guard name == name.trimmingCharacters(in: .whitespacesAndNewlines) else { throw bad("it starts or ends with a space.") }
        guard !name.unicodeScalars.contains(where: { "/\\:".unicodeScalars.contains($0) || $0.properties.generalCategory == .control }) else { throw bad("it contains /, \\, : or a control character.") }
        guard name.utf8.first != UInt8(ascii: ".") else { throw bad("it starts with a dot.") }
        let file = ext.isEmpty || key(name).hasSuffix("." + key(ext)) ? name : name + "." + ext.precomposedStringWithCanonicalMapping
        guard file.utf8.count <= 255 else { throw bad("it is too long.") }
        return (name, file)
    }

    /// True when no existing part of root/path is a link.
    static func hasNoLinks(root: String, _ path: String) throws -> Bool {
        var current = root
        // Bytes, not characters: "/" followed by an accent is still a separator to the system.
        for part in path.utf8.split(separator: UInt8(ascii: "/")) {
            current += "/" + String(decoding: part, as: UTF8.self)
            guard let item = try Disk.item(current) else { return true }
            if item.isLink { return false }
        }
        return true
    }
}
