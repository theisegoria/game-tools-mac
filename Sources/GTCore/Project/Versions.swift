import Foundation

/// A state of an asset that someone gave a name, to go back to later.
public struct AssetVersion: Sendable, Hashable, Identifiable {
    public let id: String
    /// The asset's id.
    public let asset: String
    public let name: String
    public let kind: String
    /// The content's hash, the same as an asset with this content has.
    public let sha256: String
    public let origin: Origin?
    public let date: Date
    /// Who named it.
    public let caller: Caller
    /// The name of the content in .gametools/versions. Versions with the same content share it.
    let file: String
    /// Fields this version doesn't know. Kept as they are.
    var other: [String: JSONValue] = [:]
}

/// A project that can keep named states of its assets. They stay on this Mac like the history, and are not in Git.
public protocol VersioningProject: ProjectAccess {
    /// Newest first.
    func versions(of id: String) async throws -> [AssetVersion]
    /// Names what the asset holds now. No step of the project, because nothing in it changes. A dry run only checks.
    func keepVersion(of id: String, name: String, caller: Caller, dryRun: Bool) async throws -> AssetVersion
    /// Puts a version's content and origin back into the asset, as one undoable step. The asset keeps its own name.
    /// Nothing happens when it holds that already. `version` is the name or the id.
    func restoreVersion(_ version: String, of id: String, caller: Caller, dryRun: Bool) async throws -> (asset: Asset, version: AssetVersion)
    /// Its content goes to .gametools/removed when no other version needs it.
    func forgetVersion(_ version: String, of id: String, caller: Caller, dryRun: Bool) async throws -> AssetVersion
    /// The version's content, only to be read.
    nonisolated func url(of version: AssetVersion) -> URL
}

/// .gametools/versions.json
struct VersionList {
    static let format = "gametools.versions", version = 1
    var versions: [AssetVersion] = []
    /// Top-level fields this version doesn't know. Kept as they are.
    var other: [String: JSONValue] = [:]

    init() {}

    /// Everything is checked, because anyone may have written the file.
    init(_ data: Data) throws {
        let bad = CommandError("versions.unreadable", "The list of kept versions can't be read.", next: "Move .gametools/versions.json away to start a new list. Nothing was changed.")
        guard case .object(var top)? = try? JSONDecoder().decode(JSONValue.self, from: data), top.removeValue(forKey: "format")?.stringValue == Self.format,
              let number = top.removeValue(forKey: "schemaVersion")?.intValue, number >= 1 else { throw bad }
        guard number <= Self.version else {
            throw CommandError("versions.newerVersion", "The kept versions were saved by a newer version of Game Tools.", next: "Update Game Tools.")
        }
        guard let rows = top.removeValue(forKey: "versions")?.arrayValue else { throw bad }
        other = top
        var ids = Set<String>()
        for row in rows {
            guard case .object(var o) = row else { throw bad }
            func text(_ key: String) -> String? { o.removeValue(forKey: key)?.stringValue }
            guard let id = text("id"), !id.isEmpty, ids.insert(id).inserted, let asset = text("asset"), let name = text("name"), let kind = text("kind"),
                  let sha256 = text("sha256"), sha256.count == 64, sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  let file = text("file"), file == sha256 || file.hasPrefix(sha256 + "."), ProjectPath.isPlain(file), !file.contains("/"),
                  let date = text("date").flatMap({ try? Date($0, strategy: .iso8601) }), let caller = text("caller").flatMap(Caller.init) else { throw bad }
            var origin: Origin?
            if let given = o.removeValue(forKey: "origin"), given != .null {
                guard let found = try? JSONDecoder().decode(Origin.self, from: given.data()) else { throw bad }
                origin = found
            }
            versions.append(AssetVersion(id: id, asset: asset, name: name, kind: kind, sha256: sha256, origin: origin, date: date, caller: caller, file: file, other: o))
        }
    }

    func data() throws -> Data {
        var top = other
        top["format"] = .string(Self.format)
        top["schemaVersion"] = .int(Self.version)
        top["versions"] = .array(try versions.map { v in
            var o = v.other
            for (key, value) in ["id": v.id, "asset": v.asset, "name": v.name, "kind": v.kind, "sha256": v.sha256, "file": v.file,
                                 "date": v.date.formatted(.iso8601), "caller": v.caller.rawValue] { o[key] = .string(value) }
            if let origin = v.origin { o["origin"] = try JSONValue(encoding: origin) }
            return .object(o)
        })
        return try JSONValue.object(top).data(pretty: true) + Data("\n".utf8)
    }
}

/// The project itself keeps earlier content by step, and lets go of it when a person empties the removed items. So a version has a
/// copy of its own, named by its hash. On APFS that is a clone, which takes no space until the asset changes.
///
/// The content is on disk before the list names it, and the list forgets it before it goes. So a crash can leave content that no
/// version needs, which the next `forgetVersion` puts away, but never a version without content.
extension ProjectStore: VersioningProject {
    private static let folder = ".gametools/versions", list = ".gametools/versions.json"

    public nonisolated func url(of version: AssetVersion) -> URL { root.appending(path: Self.folder + "/" + version.file) }

    private func readVersions() throws -> VersionList {
        try checkLinks(Self.list)
        return try Disk.item(rootPath + "/" + Self.list) == nil ? VersionList() : VersionList(Disk.read(rootPath + "/" + Self.list))
    }

    private func write(_ list: VersionList) throws {
        try Disk.replaceFile(rootPath + "/" + Self.list, with: list.data(), temporary: rootPath + "/" + Self.list + ".new", full: true)
    }

    public func versions(of id: String) throws -> [AssetVersion] {
        try requireOpen()
        return try readVersions().versions.filter { $0.asset == id }.reversed()
    }

    private func find(_ reference: String, of asset: Asset, in list: VersionList) throws -> AssetVersion {
        let own = list.versions.filter { $0.asset == asset.id }, key = ProjectPath.key(reference.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let found = own.first(where: { $0.id == reference }) ?? own.first(where: { ProjectPath.key($0.name) == key }) else {
            throw CommandError("version.notFound", "\(asset.name) has no version called \(reference).", next: "List its versions to see their names.")
        }
        return found
    }

    /// Unlike an asset's name it is no file name, so it may hold a / or a colon.
    static func versionName(_ given: String) throws -> String {
        let name = given.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        func bad(_ why: String) -> CommandError { CommandError("usage.badName", "\"\(given.prefix(60))\" can't be used as a name: \(why)", next: "Choose another name.") }
        guard !name.isEmpty else { throw bad("it is empty.") }
        guard !name.unicodeScalars.contains(where: { [.control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }) else { throw bad("it contains a control character.") }
        guard name.count <= 100, name.utf8.count <= 1000 else { throw bad("it is too long.") }
        return name
    }

    public func keepVersion(of id: String, name given: String, caller: Caller, dryRun: Bool) throws -> AssetVersion {
        try ready()
        let record = try record(id), asset = record.asset
        guard !record.linked else { throw Self.linked(asset) }
        let name = try Self.versionName(given)
        var list = try readVersions()
        guard !list.versions.contains(where: { $0.asset == id && ProjectPath.key($0.name) == ProjectPath.key(name) }) else {
            throw CommandError("version.exists", "\(asset.name) already has a version called \(name).", next: "Choose another name.")
        }
        switch try state(of: asset) {
        case .changedOutside: throw Self.changedOutside(asset)
        case .missing: throw Self.missing(asset)
        case .current, .outOfDate: break
        }
        let ending = (asset.path as NSString).pathExtension
        // Whole seconds, as the file has them.
        let version = AssetVersion(id: UUID().uuidString.lowercased(), asset: id, name: name, kind: asset.kind, sha256: asset.sha256, origin: asset.origin,
                                   date: Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down)), caller: caller,
                                   file: asset.sha256 + (ending.isEmpty ? "" : "." + ending))
        guard !dryRun else { return version }

        let place = Self.folder + "/" + version.file
        try checkLinks(place)
        try Disk.makeFolder(rootPath + "/" + Self.folder)
        if !holds(place, version.sha256) {
            try copy(asset.path, version.sha256, or: Self.changedOutside(asset)) { staged in
                // Something else has that name: damaged content of an earlier version.
                if try Disk.item(rootPath + "/" + place) != nil { try putAway(version.file) }
                try Disk.syncTree(rootPath + "/" + staged)
                guard try Disk.moveNew(rootPath + "/" + staged, rootPath + "/" + place) else { throw CommandError("history.taken", "\(place) is in the way.", next: "Move it out of the project, then try again.") }
            }
            try Disk.sync(rootPath + "/" + Self.folder, full: true)
        }
        checkpoint("version content")
        list.versions.append(version)
        try write(list)
        checkpoint("version list")
        return version
    }

    public func restoreVersion(_ reference: String, of id: String, caller: Caller, dryRun: Bool) throws -> (asset: Asset, version: AssetVersion) {
        try ready()
        let record = try record(id), asset = record.asset
        guard !record.linked else { throw Self.linked(asset) }
        let version = try find(reference, of: asset, in: readVersions())
        guard version.kind == asset.kind else { throw CommandError("version.otherKind", "\(version.name) is a \(version.kind), and \(asset.name) is a \(asset.kind).") }
        switch try state(of: asset) {
        case .changedOutside: throw Self.changedOutside(asset)
        case .missing: throw Self.missing(asset)
        case .current, .outOfDate: break
        }
        let place = Self.folder + "/" + version.file
        let damaged = CommandError("version.missing", "The content of the version \(version.name) is missing or was changed.", next: "Remove that version. Nothing was overwritten.")
        try checkLinks(place)
        guard try Disk.item(rootPath + "/" + place) != nil, holds(place, version.sha256) else { throw damaged }
        if dryRun || version.sha256 == asset.sha256 && version.origin == asset.origin { return (asset, version) }
        return try copy(place, version.sha256, or: damaged) { staged in
            (try replace(id, staged: URL(filePath: rootPath + "/" + staged), origin: version.origin, caller: caller, step: "Restore \(asset.name)"), version)
        }
    }

    public func forgetVersion(_ reference: String, of id: String, caller: Caller, dryRun: Bool) throws -> AssetVersion {
        try ready()
        var list = try readVersions()
        let version = try find(reference, of: record(id).asset, in: list)
        guard !dryRun else { return version }
        list.versions.removeAll { $0.id == version.id }
        try write(list)
        checkpoint("version forgotten")
        // Also what a crash left. What can't be moved now is taken along the next time.
        let needed = Set(list.versions.map(\.file))
        if (try? checkLinks(Self.folder)) != nil {
            for name in (try? Disk.names(in: rootPath + "/" + Self.folder)) ?? [] where name != ".DS_Store" && !needed.contains(name) { try? putAway(name) }
        }
        return version
    }

    /// Hands over a copy in staging that has this content, and clears what is left of it.
    private func copy<T>(_ path: String, _ hash: String, or changed: CommandError, _ use: (String) throws -> T) throws -> T {
        let folder = try stagingFolder(), name = (path as NSString).lastPathComponent
        defer { try? FileManager.default.removeItem(at: folder) }
        let staged = ".gametools/staging/" + folder.lastPathComponent + "/" + name
        do { try FileManager.default.copyItem(atPath: rootPath + "/" + path, toPath: rootPath + "/" + staged) } catch {
            throw CommandError("disk.failed", "Could not copy \(name): \(error.localizedDescription)")
        }
        // Another program may have written it since it was checked.
        guard holds(staged, hash) else { throw changed }
        return try use(staged)
    }

    /// Kept until a person empties the removed items, like everything else that leaves the project.
    private func putAway(_ file: String) throws {
        let ending = (file as NSString).pathExtension
        try checkLinks(".gametools/removed")
        _ = try Disk.moveNew(rootPath + "/" + Self.folder + "/" + file, rootPath + "/.gametools/removed/version-\(UUID().uuidString)" + (ending.isEmpty ? "" : "." + ending))
    }
}
