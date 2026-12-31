import Darwin
import Foundation

/// The open project. It holds the lock, so it is the only writer.
public actor ProjectStore: ProjectAccess {
    public nonisolated let root: URL
    let rootPath: String

    var lock: FolderLock?
    var manifest = Manifest(projectID: "")
    /// project.json as this store last read or wrote it.
    var manifestData = Data()
    /// The file it was, so that an unchanged one is not read again.
    private var manifestItem: Disk.Item?
    var log = StepLog()
    var cache = HashCache()
    private let kinds: [String: AssetKind]
    /// By kind and file hash.
    private var contents: [String: String] = [:]
    /// A journal is still on disk and must be finished before the next step.
    var unfinished = false
    /// That step was already reported as done, so it must be finished and not taken back.
    var promised = false
    /// That step was refused and everything is back in its place. Only its journal could not be deleted yet.
    var refused = false
    /// What people should know, although nothing failed. See `takeNotices`.
    var notices: [String] = []
    var lastLook: (end: ContinuousClock.Instant, took: Duration)?
    /// Whether this volume can exchange two files in one step. Where it can't, two moves do it, with the same check afterwards.
    var exchanges: Bool
    /// Which files outside the project it may read.
    let approvals: LinkApprovals
    /// Tests stop the process at named points of a save.
    let checkpoint: @Sendable (String) -> Void

    // MARK: Open and create

    /// `kinds` say which part of a source counts. Without them every change to a source makes its results out of date.
    /// `environment` can name another state folder, see StateFolder.
    public static func create(at url: URL, kinds: [AssetKind] = [], environment: [String: String] = ProcessInfo.processInfo.environment) async throws -> ProjectStore {
        do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) } catch {
            throw CommandError("disk.failed", "Could not create \(url.lastPathComponent): \(error.localizedDescription)")
        }
        let path = try realPath(url)
        guard try Disk.item(path + "/project.json") == nil else {
            throw CommandError("project.exists", "\(url.lastPathComponent) already has a project.", next: "Open it instead.")
        }
        let lock = try prepare(path)
        // Someone else may have created it while we waited for the lock.
        guard try Disk.item(path + "/project.json") == nil else {
            throw CommandError("project.exists", "\(url.lastPathComponent) already has a project.", next: "Open it instead.")
        }
        try Disk.makeFolder(path + "/Exports")
        // Leftovers of a project whose project.json was deleted don't belong to the new one.
        try setAside(path, ".gametools/journal.json", as: "journal")
        try setAside(path, ".gametools/log.json", as: "log")
        let data = try Manifest(projectID: UUID().uuidString.lowercased()).data()
        try Disk.replaceFile(path + "/project.json", with: data, temporary: path + "/.gametools/project.json.new", full: true)
        let store = ProjectStore(path, lock, kinds, true, environment, { _ in })
        try await store.start()
        return store
    }

    public static func open(at url: URL, kinds: [AssetKind] = [], environment: [String: String] = ProcessInfo.processInfo.environment) async throws -> ProjectStore {
        try await open(at: url, kinds: kinds, environment: environment, checkpoint: { _ in })
    }

    static func open(at url: URL, kinds: [AssetKind] = [], exchanges: Bool = true, environment: [String: String] = ProcessInfo.processInfo.environment,
                     checkpoint: @escaping @Sendable (String) -> Void) async throws -> ProjectStore {
        let missing = CommandError("project.notFound", "There is no project in \(url.lastPathComponent).", next: "Choose a folder with a project.json, or create a project.")
        guard let path = try? realPath(url), let item = try Disk.item(path + "/project.json") else { throw missing }
        guard item.isFile else { throw ProjectPath.unsafe("project.json") }
        let store = ProjectStore(path, try prepare(path), kinds, exchanges, environment, checkpoint)
        try await store.start()
        return store
    }

    /// Lets go of the project. Later calls fail with "project.closed".
    public func close() async { lock = nil }

    private init(_ path: String, _ lock: FolderLock, _ kinds: [AssetKind], _ exchanges: Bool, _ environment: [String: String],
                 _ checkpoint: @escaping @Sendable (String) -> Void) {
        rootPath = path
        root = URL(filePath: path, directoryHint: .isDirectory)
        self.lock = lock
        self.kinds = Dictionary(kinds.map { ($0.id, $0) }) { first, _ in first }
        self.exchanges = exchanges
        approvals = LinkApprovals(environment)
        self.checkpoint = checkpoint
    }

    static func realPath(_ url: URL) throws -> String {
        let path = url.path(percentEncoded: false)
        guard let real = realpath(path, nil) else { throw Disk.failure("open", path) }
        defer { free(real) }
        return String(cString: real)
    }

    /// Makes the folders, takes the lock and keeps .gametools out of Git.
    private static func prepare(_ path: String) throws -> FolderLock {
        let isNew = try Disk.item(path + "/.gametools") == nil
        try Disk.makeFolder(path + "/.gametools")
        let lock = try FolderLock(path + "/.gametools/lock")
        for folder in [".gametools/staging", ".gametools/removed", ".gametools/jobs", "Assets"] { try Disk.makeFolder(path + "/" + folder) }
        if try isNew || Disk.item(path + "/.gametools/.gitignore") == nil {
            try ignoreInGit(path)
            // Works even when the project's own .gitignore can't be changed. Written last, so a crash repeats this.
            try Disk.replaceFile(path + "/.gametools/.gitignore", with: Data("*\n".utf8), temporary: path + "/.gametools/gitignore.new", full: false)
        }
        return lock
    }

    /// Adds one line at the end. The rest of the file, its line endings and its permissions stay as they are.
    private static func ignoreInGit(_ path: String) throws {
        let file = path + "/.gitignore"
        var text = Data()
        if let item = try Disk.item(file) {
            guard item.isFile, let found = try? Disk.read(file) else { return }
            text = found
        }
        let lines = text.split(separator: UInt8(ascii: "\n")).map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespaces.union(["\r"])) }
        if lines.contains(where: { [".gametools", ".gametools/", "/.gametools", "/.gametools/"].contains($0) }) { return }
        let ending = text.range(of: Data("\r\n".utf8)) == nil ? "\n" : "\r\n"
        let line = (text.isEmpty || text.last == UInt8(ascii: "\n") ? "" : ending) + ".gametools/" + ending
        guard let fd = try? Disk.open(file, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW_ANY) else { return }
        defer { Darwin.close(fd) }
        try Disk.write(Data(line.utf8), to: fd, path: file)
    }

    private func start() throws {
        try recover()
        try load()
        lookAtKept()
        // Nothing in staging is part of the project. We hold the lock, so nobody is writing there.
        for name in (try? Disk.names(in: rootPath + "/.gametools/staging")) ?? [] {
            try? FileManager.default.removeItem(atPath: rootPath + "/.gametools/staging/" + name)
        }
    }

    func load() throws {
        try take(Disk.read(rootPath + "/project.json"))
        log = StepLog()
        guard try Disk.item(rootPath + "/.gametools/log.json") != nil else { return }
        do {
            let found = try JSONDecoder().decode(StepLog.self, from: Disk.read(rootPath + "/.gametools/log.json"))
            try found.check()
            log = found
        } catch {
            // The assets are fine without it. Keep the file and start a new history.
            try Self.setAside(rootPath, ".gametools/log.json", as: "log")
        }
    }

    /// Everything in the file is checked first, so a bad one changes nothing here.
    private func take(_ data: Data) throws {
        let new = try Manifest(data)
        for record in new.assets.values where !record.linked { try checkLinks(record.asset.path) }
        manifest = new
        manifestData = data
    }

    /// Takes over a project.json that another program changed, for example a Git pull. The history stays, and a step that
    /// no longer fits can't be undone. A file that can't be read is left alone, and what we know stays too.
    private func follow() throws {
        let path = rootPath + "/project.json"
        guard let item = try Disk.item(path) else {
            throw CommandError("project.unreadable", "project.json is missing.", next: "Restore it, for example from Git. Then try again.")
        }
        if item == manifestItem { return }
        let data = try Disk.read(path)
        if data != manifestData { try take(data) }
        manifestItem = item
    }

    /// For reading. An unfinished step is newer than the file.
    private func look() { if lock != nil, !unfinished { try? follow() } }

    static func setAside(_ root: String, _ relative: String, as name: String) throws {
        guard try Disk.item(root + "/" + relative) != nil else { return }
        _ = try Disk.moveNew(root + "/" + relative, root + "/.gametools/removed/\(name)-\(UUID().uuidString).json")
    }

    // MARK: Reading

    public func assets() -> [Asset] {
        look()
        return manifest.assets.values.map(\.asset).sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    public func settings() -> JSONValue { look(); return manifest.settings }

    /// Oldest first. Undone steps come last and can be redone.
    public func history() -> [ProjectStep] {
        log.steps.enumerated().map { ProjectStep($1, isUndone: $0 >= log.position) }
    }

    public func asset(_ reference: String) throws -> Asset {
        look()
        if let record = manifest.assets[reference] { return record.asset }
        let found = assets().filter { $0.name == reference }
        if found.count > 1 {
            throw CommandError("asset.ambiguous", "\(found.count) assets are called \(reference): \(found.map { "\($0.kind) \($0.id)" }.joined(separator: ", ")).", next: "Use the id.")
        }
        guard let one = found.first else { throw Self.notFound(reference) }
        return one
    }

    public func state(of asset: Asset) throws -> AssetState {
        try requireOpen()
        let record = try record(asset.id)
        guard let hash = try currentHash(record) else { return .missing }
        if hash != record.asset.sha256 { return .changedOutside }
        for source in record.asset.origin?.sources ?? [] {
            // A removed or missing source leaves nothing to compare with, so it doesn't count as changed. Nor does one that may not be read.
            guard let from = manifest.assets[source.asset], isAllowed(from.asset) else { continue }
            let now = try currentHash(from)
            if from.asset.sha256 == source.sha256, now == nil || now == source.sha256 { continue }
            guard let now, let content = source.content, contentHash(from, now) == content else { return .outOfDate }
        }
        return .current
    }

    /// The hash of the part that counts, of the file that is there now. nil when that can't be said.
    private func contentHash(_ record: AssetRecord, _ hash: String) -> String? {
        guard let kind = kinds[record.asset.kind], kind.content != nil else { return nil }
        let key = kind.id + "\0" + hash
        if let known = contents[key] { return known }
        // Saved again while it was read? Then these two don't belong together.
        guard let path = try? approvals.path(of: record.asset, in: rootPath),
              let found = try? kind.contentHash(of: URL(filePath: path, directoryHint: kind.isFolder ? .isDirectory : .notDirectory)),
              (try? currentHash(record)) == hash else { return nil }
        contents[key] = found
        return found
    }

    /// An asset whose path leaves the project without a person's yes, or now passes through a link, gets a path that doesn't exist.
    public nonisolated func url(of asset: Asset) -> URL {
        guard let path = try? approvals.path(of: asset, in: rootPath) else { return root.appending(path: ".gametools/unsafe-path", directoryHint: .notDirectory) }
        return URL(filePath: path)
    }

    public nonisolated func isAllowed(_ asset: Asset) -> Bool { !asset.isLinked || (try? approvals.path(of: asset, in: rootPath)) != nil }

    // MARK: Writing

    public func stagingFolder() throws -> URL {
        try requireOpen()
        try checkLinks(".gametools/staging")
        let path = rootPath + "/.gametools/staging/" + UUID().uuidString
        try Disk.makeFolder(path)
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    public func add(staged: URL, name: String, kind: String, tool: String, origin: Origin?, caller: Caller) throws -> Asset {
        try ready()
        let source = try stagedPath(staged)
        let clean = try ProjectPath.cleanName(name, extension: staged.pathExtension)
        let path = "Assets/" + clean.file
        try requireFree(path)
        let hash = try hashStaged(source)
        let asset = Asset(id: UUID().uuidString.lowercased(), name: clean.name, kind: kind, tool: tool, path: path, sha256: hash, origin: try Self.stored(origin))
        let step = Step(id: UUID().uuidString, kind: .add, name: "Add \(clean.name)", caller: caller, before: nil, after: AssetRecord(asset))
        try perform(step, [Move(from: source, to: path)])
        removeEmptyParent(of: source)
        return asset
    }

    public func link(_ file: URL, name: String, kind: String, tool: String, origin: Origin?, caller: Caller) throws -> Asset {
        try ready()
        guard caller == .hand else { throw CommandError("approval.required", "Linking a file outside the project needs a person's approval.", next: "Do it by hand in the Game Tools app.") }
        let path = try LinkApprovals.check(file, kinds[kind], project: rootPath), clean = try ProjectPath.cleanName(name).name
        if let old = manifest.assets.values.first(where: { $0.linked && $0.asset.path == path }) {
            _ = try approvals.path(of: old.asset, in: rootPath)   // came with the project, and only has to be allowed
            throw CommandError("asset.exists", "\((path as NSString).lastPathComponent) is linked already, as \(old.asset.name).", next: "Use that one.")
        }
        let hash = try FileHash.sha256(path: path, cache: &cache, allowLinks: false)
        let asset = Asset(id: UUID().uuidString.lowercased(), name: clean, kind: kind, tool: tool, path: path, sha256: hash, origin: try Self.stored(origin))
        // The agreement first: a stop in between leaves one that nothing uses, and not a link that can't be read.
        let isNew = !approvals.allows(path, in: rootPath)
        try approvals.allow(path, in: rootPath)
        do {
            try perform(Step(id: UUID().uuidString, kind: .add, name: "Link \(clean)", caller: caller, before: nil, after: AssetRecord(asset, linked: true)), [])
        } catch {
            if isNew { approvals.forget(path, in: rootPath) }
            throw error
        }
        return asset
    }

    public func allowLink(_ id: String, file: URL, caller: Caller, dryRun: Bool) throws -> Asset {
        try ready()
        guard caller != .agent else { throw CommandError("approval.required", "Allowing a file outside the project needs a person's approval.", next: "Do it by hand in the Game Tools app.") }
        let asset = try record(id).asset
        guard asset.isLinked else { throw CommandError("asset.notLinked", "\(asset.name) is in the project, so there is nothing to allow.") }
        guard try LinkApprovals.check(file, kinds[asset.kind], project: rootPath) == asset.path else {
            throw CommandError("asset.otherFile", "\(asset.name) is not that file.", next: "See its path with asset.inspect.")
        }
        if !dryRun { try approvals.allow(asset.path, in: rootPath) }
        return asset
    }

    public func replace(_ id: String, staged: URL, origin: Origin?, caller: Caller) throws -> Asset {
        try replace(id, staged: staged, origin: origin, caller: caller, step: nil)
    }

    /// `step` is what the history calls it. Otherwise "Replace …".
    func replace(_ id: String, staged: URL, origin: Origin?, caller: Caller, step called: String?) throws -> Asset {
        let before = try readyRecord(id)
        guard !before.linked else { throw Self.linked(before.asset) }
        let source = try stagedPath(staged)
        try requireUnchanged(before)
        var after = before
        after.asset.sha256 = try hashStaged(source)
        after.asset.origin = try Self.stored(origin)
        if after == before { return before.asset }
        let step = Step(id: UUID().uuidString, kind: .replace, name: called ?? "Replace \(before.asset.name)", caller: caller, before: before, after: after, keptHash: before.asset.sha256)
        try perform(step, [Move(from: source, to: step.oldPath, hash: before.asset.sha256, through: after.asset.path, placed: after.asset.sha256)])
        removeEmptyParent(of: source)
        return after.asset
    }

    public func rename(_ id: String, to name: String, caller: Caller) throws -> Asset {
        let before = try readyRecord(id)
        var after = before
        var moves: [Move] = []
        if before.linked {
            after.asset.name = try ProjectPath.cleanName(name).name
        } else {
            let old = before.asset.path as NSString
            let clean = try ProjectPath.cleanName(name, extension: old.pathExtension)
            after.asset.name = clean.name
            after.asset.path = old.deletingLastPathComponent + "/" + clean.file
            if after.asset.path != before.asset.path {
                try requireFree(after.asset.path, except: before.asset.path)
                try requirePresent(before)
                moves = [Move(from: before.asset.path, to: after.asset.path)]
            }
        }
        if after == before { return before.asset }
        try perform(Step(id: UUID().uuidString, kind: .rename, name: "Rename \(before.asset.name) to \(after.asset.name)", caller: caller, before: before, after: after), moves)
        return after.asset
    }

    /// A linked file stays where it is. Only the project forgets it.
    public func remove(_ id: String, caller: Caller) throws {
        let before = try readyRecord(id)
        var step = Step(id: UUID().uuidString, kind: .remove, name: "Remove \(before.asset.name)", caller: caller, before: before, after: nil)
        var moves: [Move] = []
        // The file may have been changed outside. It is kept as it is now, so nothing is lost.
        if !before.linked, let hash = try currentHash(before) {
            step.keptHash = hash
            moves = [Move(from: before.asset.path, to: step.oldPath, hash: hash)]
        }
        try perform(step, moves)
    }

    public func acceptOutsideChange(_ id: String, caller: Caller) throws -> Asset {
        let before = try readyRecord(id)
        guard let hash = try currentHash(before) else { throw Self.missing(before.asset) }
        if hash == before.asset.sha256 { return before.asset }
        var after = before
        after.asset.sha256 = hash
        try perform(Step(id: UUID().uuidString, kind: .accept, name: "Accept changes to \(before.asset.name)", caller: caller, before: before, after: after), [])
        return after.asset
    }

    public func undo(by caller: Caller) throws -> String? {
        try ready()
        guard log.position > 0 else { return nil }
        let step = log.steps[log.position - 1]
        try requireOwn(ProjectStep(step, isUndone: false), caller)
        try requireRecord(step, step.after)
        var moves: [Move] = []
        switch step.kind {
        case .add:
            if let after = step.after, !after.linked {
                try requireUnchanged(after)
                moves = [Move(from: after.asset.path, to: step.newPath, hash: after.asset.sha256)]
            }
        case .replace:
            guard step.before != nil, let after = step.after else { break }
            try requireUnchanged(after)
            try requireKept(step.oldPath, step.keptHash)
            moves = [Move(from: step.oldPath, to: step.newPath, hash: after.asset.sha256, through: after.asset.path, placed: step.keptHash)]
        case .remove:
            guard let before = step.before else { break }
            if !before.linked { try requireFree(before.asset.path) }
            if step.keptHash != nil {
                try requireKept(step.oldPath, step.keptHash)
                moves = [Move(from: step.oldPath, to: before.asset.path)]
            }
        case .rename: moves = try renameMoves(step.after, step.before)
        case .accept: break
        }
        var next = log
        next.position -= 1
        next.steps[next.position].undoneBy = caller
        try commit(step.after, step.before, next, next.position, moves)
        return step.displayName
    }

    public func redo(by caller: Caller) throws -> String? {
        try ready()
        guard log.position < log.steps.count else { return nil }
        let step = log.steps[log.position]
        try requireOwn(ProjectStep(step, isUndone: true), caller)
        try requireRecord(step, step.before)
        var moves: [Move] = []
        switch step.kind {
        case .add:
            if let after = step.after, !after.linked {
                try requireFree(after.asset.path)
                try requireKept(step.newPath, after.asset.sha256)
                moves = [Move(from: step.newPath, to: after.asset.path)]
            }
        case .replace:
            guard let before = step.before, let after = step.after else { break }
            try requireUnchanged(before)
            try requireKept(step.newPath, after.asset.sha256)
            moves = [Move(from: step.newPath, to: step.oldPath, hash: before.asset.sha256, through: before.asset.path, placed: after.asset.sha256)]
        case .remove:
            guard let before = step.before, !before.linked else { break }
            guard try currentHash(before) == step.keptHash else { throw Self.changedOutside(before.asset) }
            if let hash = step.keptHash { moves = [Move(from: before.asset.path, to: step.oldPath, hash: hash)] }
        case .rename: moves = try renameMoves(step.before, step.after)
        case .accept: if let after = step.after { try requireUnchanged(after) }
        }
        var next = log
        next.steps[next.position].undoneBy = nil
        next.position += 1
        try commit(step.before, step.after, next, next.position - 1, moves)
        return step.displayName
    }

    /// `name` is the exact file or folder name. Paths in the result are relative to the project.
    public func publishExport(staged: URL, profile: String, name: String) throws -> [OutputFile] {
        try publishExport([(staged, name)], profile: profile)
    }

    /// The outputs come in the order of `items`.
    public func publishExport(_ items: [(staged: URL, name: String)], profile: String) throws -> [OutputFile] {
        try finishLast()   // project.json is not written, so it may be broken
        guard !items.isEmpty else { return [] }
        let folder = "Exports/" + (try ProjectPath.cleanName(profile).name)
        try checkLinks(folder)
        // Every name first, before anything is hashed or moved.
        let inUse = try Disk.item(rootPath + "/" + folder) == nil ? [] : Set(Disk.names(in: rootPath + "/" + folder).map(ProjectPath.key))
        var moves: [Move] = [], names = Set<String>(), sources = Set<String>()
        for item in items {
            let source = try stagedPath(item.staged), name = try ProjectPath.cleanName(item.name).file
            guard !inUse.contains(ProjectPath.key(name)) else { throw CommandError("export.exists", "\(folder)/\(name) already exists.", next: "Choose another name.") }
            guard names.insert(ProjectPath.key(name)).inserted, sources.insert(source).inserted else {
                throw CommandError("export.sameName", "\(name) is in this export twice.", next: "Give each part its own name.")
            }
            moves.append(Move(from: source, to: folder + "/" + name))
        }
        for path in sources where sources.contains(where: { path.hasPrefix($0 + "/") }) {
            throw CommandError("export.sameName", "One part of this export is inside another.", next: "Stage them beside each other.")
        }
        var outputs: [OutputFile] = [], hashes: [String] = []
        for move in moves {
            let source = rootPath + "/" + move.from
            hashes.append(try hashStaged(move.from))
            for file in try Disk.item(source)?.isFolder == true ? FileHash.files(in: source).map({ "/" + $0 }) : [""] {
                // The disk may spell é in another way than the project does. Both spellings open the file.
                outputs.append(OutputFile(path: (move.to + file).precomposedStringWithCanonicalMapping, size: Int(try Disk.item(source + file)?.size ?? 0),
                                          sha256: try FileHash.sha256(path: source + file, cache: &cache)))
            }
        }
        try Disk.makeFolder(rootPath + "/Exports")
        try Disk.makeFolder(rootPath + "/" + folder)
        if moves.count == 1 {
            // One rename is already all or nothing.
            try Disk.syncTree(rootPath + "/" + moves[0].from)
            guard try Disk.moveNew(rootPath + "/" + moves[0].from, rootPath + "/" + moves[0].to) else {
                throw CommandError("export.exists", "\(moves[0].to) already exists.", next: "Choose another name.")
            }
            try Disk.sync(rootPath + "/" + folder, full: true)
        } else {
            do { try commitExport(moves, hashes) } catch let error as CommandError where error.code == "asset.exists" {
                throw CommandError("export.exists", error.message, next: error.next)
            }
        }
        for move in moves { removeEmptyParent(of: move.from) }
        return outputs
    }

    // MARK: Checks

    static func notFound(_ reference: String) -> CommandError { CommandError("asset.notFound", "There is no asset called \(reference).", next: "List the assets to see their names.") }
    static func missing(_ asset: Asset) -> CommandError { CommandError("asset.missing", "The file of \(asset.name) is missing: \(asset.path)", next: "Put it back, or remove the asset.") }
    static func linked(_ asset: Asset) -> CommandError { CommandError("asset.linked", "\(asset.name) is a file outside the project and is not changed from here.") }
    static func changedOutside(_ asset: Asset) -> CommandError {
        CommandError("asset.changedOutside", "Another program changed \(asset.name).", next: "Accept the change first. Nothing was overwritten.")
    }

    /// Ids, paths and settings come back from disk in one form. Use that form from the start.
    private static func stored(_ origin: Origin?) throws -> Origin? {
        guard let origin else { return nil }
        do { return try JSONDecoder().decode(Origin.self, from: JSONEncoder().encode(origin)) } catch {
            throw CommandError("asset.badOrigin", "The settings can't be saved. They may contain a number that is not finite.")
        }
    }

    func requireOpen() throws {
        guard lock != nil else { throw CommandError("project.closed", "This project is closed.", next: "Open it again.") }
    }

    /// Before every write: still ours, last step finished, and what project.json says now.
    func ready() throws {
        try finishLast()
        try follow()
        // On a project that keeps very much, only so often that it takes a small part of the time.
        if lastLook.map({ .now >= $0.end + $0.took * 20 }) ?? true { lookAtKept() }
    }

    private func finishLast() throws {
        try requireOpen()
        if unfinished { try recover(); try load() }
    }

    /// The record a step starts from. Refused when project.json has just given it other content: the caller decided without
    /// having seen that. Asking again is a new decision.
    private func readyRecord(_ id: String) throws -> AssetRecord {
        let seen = manifest.assets[id]
        try ready()
        let now = try record(id)
        guard seen == nil || seen == now else {
            throw CommandError("asset.changedOutside", "Another program changed \(now.asset.name).", next: "Look at it, then try again. Nothing was overwritten.")
        }
        return now
    }

    func record(_ id: String) throws -> AssetRecord {
        guard let record = manifest.assets[id] else { throw Self.notFound(id) }
        return record
    }

    func checkLinks(_ path: String) throws {
        guard try ProjectPath.hasNoLinks(root: rootPath, path) else { throw ProjectPath.unsafe(path) }
    }

    /// nil when the file is missing.
    private func currentHash(_ record: AssetRecord) throws -> String? {
        let path = try approvals.path(of: record.asset, in: rootPath)
        guard try Disk.item(path) != nil else { return nil }
        return try FileHash.sha256(path: path, cache: &cache)
    }

    private func requirePresent(_ record: AssetRecord) throws {
        try checkLinks(record.asset.path)
        guard try Disk.item(rootPath + "/" + record.asset.path) != nil else { throw Self.missing(record.asset) }
    }

    private func requireUnchanged(_ record: AssetRecord) throws {
        guard let hash = try currentHash(record) else { throw Self.missing(record.asset) }
        guard hash == record.asset.sha256 else { throw Self.changedOutside(record.asset) }
    }

    private func requireKept(_ path: String, _ hash: String?) throws {
        try checkLinks(path)
        guard try Disk.item(rootPath + "/" + path) != nil, try FileHash.sha256(path: rootPath + "/" + path, cache: &cache) == hash else {
            throw CommandError("history.missing", "The earlier content in .gametools/removed is missing or was changed.", next: "This step can't be undone or redone.")
        }
    }

    /// project.json may have been edited or pulled from Git since this step.
    private func requireRecord(_ step: Step, _ expected: AssetRecord?) throws {
        guard manifest.assets[step.assetID] == expected else {
            throw CommandError("project.changedOutside", "project.json changed since \"\(step.name)\", so that step can't be undone or redone.")
        }
    }

    private func requireOwn(_ step: ProjectStep, _ caller: Caller) throws {
        guard !step.isFree(for: caller) else { return }
        let doing = step.isUndone ? "redoing" : "undoing", act = step.isUndone ? "Redo" : "Undo"
        if step.caller == caller {
            throw CommandError("approval.required", "A person undid the step \"\(step.name)\", so redoing it needs a person's approval.",
                               next: "\(act) it by hand in the Game Tools app.")
        }
        throw CommandError("approval.required", "Someone else made the step \"\(step.name)\", so \(doing) it needs a person's approval.",
                           next: "\(act) it by hand in the Game Tools app.")
    }

    private func renameMoves(_ from: AssetRecord?, _ to: AssetRecord?) throws -> [Move] {
        guard let from, let to, !from.linked, from.asset.path != to.asset.path else { return [] }
        try requireFree(to.asset.path, except: from.asset.path)
        try requirePresent(from)
        return [Move(from: from.asset.path, to: to.asset.path)]
    }

    /// Names that differ only in case or accents form count as the same.
    private func requireFree(_ path: String, except own: String? = nil) throws {
        try checkLinks((path as NSString).deletingLastPathComponent)
        let key = ProjectPath.key(path)
        let used = manifest.assets.values.contains { !$0.linked && $0.asset.path != own && ProjectPath.key($0.asset.path) == key }
        if try used || taken(path, except: own) {
            throw CommandError("asset.exists", "\((path as NSString).lastPathComponent) already exists.", next: "Choose another name.")
        }
    }

    private func taken(_ path: String, except own: String? = nil) throws -> Bool {
        let folder = (path as NSString).deletingLastPathComponent, key = ProjectPath.key(path)
        guard try Disk.item(rootPath + "/" + folder) != nil else { return false }
        return try Disk.names(in: rootPath + "/" + folder).contains { folder + "/" + $0 != own && ProjectPath.key(folder + "/" + $0) == key }
    }

    /// Only finished work inside .gametools/staging or a job folder may be moved in. Never a person's own file.
    private func stagedPath(_ url: URL) throws -> String {
        let outside = CommandError("asset.notStaged", "\(url.lastPathComponent) is not in the project's staging folder.", next: "Copy it into a staging folder first.")
        guard let parent = try? Self.realPath(url.deletingLastPathComponent()), parent.hasPrefix(rootPath + "/") else { throw outside }
        let path = String(parent.dropFirst(rootPath.count + 1)) + "/" + url.lastPathComponent
        guard ProjectPath.isStaged(path) else { throw outside }
        try checkLinks(path)
        guard try Disk.item(rootPath + "/" + path) != nil else { throw CommandError("file.missing", "\(url.lastPathComponent) does not exist.") }
        return path
    }

    private func hashStaged(_ path: String) throws -> String {
        try FileHash.sha256(path: rootPath + "/" + path, cache: &cache, allowLinks: false)
    }

    private func removeEmptyParent(of staged: String) {
        let parent = (staged as NSString).deletingLastPathComponent
        // rmdir only removes an empty folder.
        if parent.hasPrefix(".gametools/staging/") { rmdir(rootPath + "/" + parent) }
    }
}
