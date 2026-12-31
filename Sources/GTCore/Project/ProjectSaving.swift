import Darwin
import Foundation

/// How a step reaches the disk:
/// 1. The new content is synced where it is staged.
/// 2. The journal is written. After a crash from here on, the next open finishes the step.
/// 3. Files move. What was taken out of Assets is checked again: another program may have written it after the first check.
///    Then it goes back into its place, and the step doesn't happen.
/// 4. project.json and the log are replaced, the journal goes away.
/// Every part of 3 and 4 can be repeated safely, so a crash anywhere leaves the old or the new state.
/// An export of several things takes the same way, but leaves project.json and the log alone.
///
/// One gap is left. A program that opened the file before the exchange still writes into it afterwards, and can do so after the
/// check. The new content is then in Assets and what that program wrote is in .gametools/removed, under the step's id and "-old" or "-new".
/// `lookAtKept` finds that later and says so.
extension ProjectStore {
    private var journalPath: String { rootPath + "/.gametools/journal.json" }

    /// A new step. Undone steps after it leave the history, but their content stays in .gametools/removed:
    /// the new step may come from an agent or a finished job, and the undone work may be the only copy.
    func perform(_ step: Step, _ moves: [Move]) throws {
        var next = log
        next.steps.removeSubrange(next.position...)
        next.steps.append(step)
        next.position += 1
        try commit(step.before, step.after, next, next.position - 1, moves)
    }

    /// `index` is the step in `nextLog` that this does, undoes or redoes.
    func commit(_ before: AssetRecord?, _ after: AssetRecord?, _ given: StepLog, _ index: Int, _ moves: [Move]) throws {
        guard (try? Disk.read(rootPath + "/project.json")) == manifestData else {
            // Changed in the last moment. The next try reads it.
            throw CommandError("project.changedOutside", "Another program changed project.json.", next: "Try again. Nothing was overwritten.")
        }
        var next = manifest
        if let before { next.assets[before.asset.id] = nil }
        if let after { next.assets[after.asset.id] = after }
        let data = try next.data()
        var nextLog = given
        // Written to between here and the check after the move? Then that check finds it, and the step doesn't happen.
        nextLog.steps[index].kept = moves.first { $0.hash != nil }.flatMap { Disk.stamp(rootPath + "/" + ($0.through ?? $0.from)) }
        let journal = Journal(moves: moves, manifest: String(decoding: data, as: UTF8.self),
                              log: String(decoding: try Self.encoder.encode(nextLog), as: UTF8.self), previousManifest: FileHash.sha256(manifestData))
        try Disk.makeFolder(rootPath + "/Assets")
        for move in moves {
            for path in [move.from, move.to, move.through].compactMap({ $0 }) { try checkLinks(path) }
            guard try move.hash == nil || Disk.item(rootPath + "/" + move.to) == nil else { throw CommandError("history.taken", "\(move.to) is in the way.", next: "Move it out of the project, then try again.") }
        }
        do { try begin(journal) } catch is ChangedOutside {
            guard let asset = (before ?? after)?.asset else { throw CommandError("asset.changedOutside", "Another program changed the project.") }
            throw try Disk.item(rootPath + "/" + asset.path) == nil ? Self.missing(asset) : Self.changedOutside(asset)
        }
        // The journal holds the whole new state, so the step counts from here even if the last writes must wait.
        manifest = next
        manifestData = data
        log = nextLog
        do { try finish(journal) } catch { unfinished = true; promised = true }
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    /// Moves staged things into Exports as one set. `hashes` belong to `moves`, in the same order.
    func commitExport(_ moves: [Move], _ hashes: [String]) throws {
        let journal = Journal(moves: moves, exported: hashes)
        try journal.check()
        try begin(journal)
        do { try finish(journal) } catch { unfinished = true }
    }

    /// Writes the journal and does its moves. If one fails, the earlier ones are put back.
    private func begin(_ journal: Journal) throws {
        for move in journal.moves where ProjectPath.isStaged(move.from) { try Disk.syncTree(rootPath + "/" + move.from) }
        checkpoint("staged")
        do {
            try Disk.replaceFile(journalPath, with: Self.encoder.encode(journal), temporary: journalPath + ".new", full: true)
        } catch {
            unlink(journalPath)
            unfinished = (try? Disk.item(journalPath)) != .some(nil)
            throw error
        }
        checkpoint("journal")

        var done: [Move] = [], count = 0
        do {
            for move in journal.moves {
                if let place = move.through {
                    try exchange(move, place) { count += 1; checkpoint("move \(count)") }
                } else { try apply(move) }
                done.append(move)
                count += 1
                checkpoint("move \(count)")
            }
            // Syncing first gives a program that was just writing the time to finish.
            for folder in folders(journal) { try? Disk.sync(rootPath + "/" + folder) }
            for move in journal.moves where !holds(move.to, move.hash) { throw ChangedOutside() }
            checkpoint("checked")
        } catch let stuck as Stuck {
            unfinished = true
            throw stuck.cause
        } catch {
            try takeBack(done)
            throw error
        }
    }

    /// Finishes a step that was interrupted. Does nothing when there is none.
    func recover() throws {
        guard try Disk.item(journalPath) != nil else { unfinished = false; promised = false; return }
        guard let journal = try? JSONDecoder().decode(Journal.self, from: Disk.read(journalPath)) else {
            throw Journal.unreadable
        }
        try journal.check()
        if refused {
            guard unlink(journalPath) == 0 || errno == ENOENT else { throw Disk.failure("finish", journalPath) }
            unfinished = false
            refused = false
            return
        }
        if let hashes = journal.exported {
            try recoverExport(journal.moves, hashes)
            try finish(journal)
            unfinished = false
            return
        }
        guard let manifest = journal.manifest else { throw Journal.unreadable }
        let places = Dictionary(try Manifest(Data(manifest.utf8)).assets.values.map { ($0.asset.path, $0.asset.sha256) }) { first, _ in first }
        let current = (try? Disk.read(rootPath + "/project.json")).map(FileHash.sha256), new = FileHash.sha256(Data(manifest.utf8))
        // Once project.json is the new one, or a caller was told that the step is done, it is.
        let decided = promised || current == new
        for move in journal.moves {
            for path in [move.from, move.to, move.through].compactMap({ $0 }) { try checkLinks(path) }
            guard try move.hash == nil ? repeatMove(move, places[move.to], decided) : resume(move, decided) else { return try abandon(journal) }
            checkpoint("recovered move")
        }
        // Someone edited project.json after the crash. Keep their version too.
        if let current, ![journal.previousManifest, new].contains(current) { try Self.setAside(rootPath, "project.json", as: "project") }
        try finish(journal)
        unfinished = false
        promised = false
    }

    // MARK: Moves that check what they moved

    /// What a step was about to take away isn't what it expected.
    private struct ChangedOutside: Error {}

    func holds(_ path: String, _ hash: String?) -> Bool {
        hash == nil || (try? FileHash.sha256(path: rootPath + "/" + path, cache: &cache)) == hash
    }

    /// The content that was taken out could not go back. The journal has to stay, because it knows where that content is.
    private struct Stuck: Error { let cause: any Error }

    /// `from` goes into the place, and what is there goes to `to`. `between` is called halfway.
    private func exchange(_ move: Move, _ place: String, _ between: () -> Void) throws {
        guard try Disk.item(rootPath + "/" + place) != nil else { throw ChangedOutside() }
        var at = move.from
        do {
            if try swap(move.from, place) {
                between()
                do { return try keep(move.from, move.to) } catch { throw Stuck(cause: error) }
            }
            at = move.to
            try keep(place, move.to)
            between()
            do { if try land(move.from, place) { return } } catch { throw Stuck(cause: error) }
        } catch let stuck as Stuck {
            do { try putBack(move, at: at) } catch { throw Stuck(cause: error) }
            throw stuck.cause
        }
        // Another program saved between the two moves. Its version stays, and the one from before is kept.
        try setAside(move.to)
        throw ChangedOutside()
    }

    /// false when this volume can't exchange. Then nothing has moved.
    @discardableResult private func swap(_ one: String, _ other: String) throws -> Bool {
        guard exchanges else { return false }
        let a = rootPath + "/" + one, b = rootPath + "/" + other, first = try Disk.item(a), second = try Disk.item(b)
        guard try Disk.swap(a, b) else { exchanges = false; return false }
        if let first, let now = try? Disk.item(b) { cache.moved(from: first, to: now) }
        if let second, let now = try? Disk.item(a) { cache.moved(from: second, to: now) }
        return true
    }

    /// false when something is there already. Then nothing has moved.
    private func land(_ from: String, _ to: String) throws -> Bool {
        let item = try Disk.item(rootPath + "/" + from)
        guard try Disk.moveNew(rootPath + "/" + from, rootPath + "/" + to) else { return false }
        if let item, let now = try? Disk.item(rootPath + "/" + to) { cache.moved(from: item, to: now) }
        return true
    }

    private func keep(_ from: String, _ to: String) throws {
        guard try land(from, to) else { throw CommandError("history.taken", "\(to) is in the way.") }
    }

    /// Puts what was taken out, and is now `at` this path, back into its place. When yet another version is there by now, that one
    /// is newer and stays, and this one is kept in .gametools/removed.
    private func putBack(_ move: Move, at: String) throws {
        guard let place = move.through else {
            if try !land(move.to, move.from) { try setAside(move.to) }
            return
        }
        if try Disk.item(rootPath + "/" + place) == nil {
            if try land(at, place) { return }
        } else if holds(place, move.placed) {
            checkpoint("putting back")
            if try swap(at, place) {
                // Saved once more in this very moment.
                if !holds(at, move.placed) { try swap(at, place) }
            } else {
                try keep(place, move.from)
                if holds(move.from, move.placed) {
                    if try land(at, place) { return }
                } else if try !land(move.from, place) { try setAside(move.from) }
                return try setAside(at)
            }
        }
        if !holds(at, move.placed) { try setAside(at) } else if at != move.from { try keep(at, move.from) }
    }

    private func setAside(_ path: String) throws {
        _ = try Disk.moveNew(rootPath + "/" + path, rootPath + "/.gametools/removed/unplaced-\(UUID().uuidString)")
    }

    /// After a crash: goes on with a checked move from wherever it stopped. false when the asset turns out to be changed by another
    /// program. Then that version is in its place, and the step must not happen.
    private func resume(_ move: Move, _ decided: Bool) throws -> Bool {
        let waiting = try Disk.item(rootPath + "/" + move.from) != nil, kept = try Disk.item(rootPath + "/" + move.to) != nil
        if let place = move.through {
            let there = try Disk.item(rootPath + "/" + place) != nil
            switch (waiting, kept) {
            case (true, true):
                // Halfway on a volume that can't exchange. If the place is filled, that is newer.
                guard try !there && land(move.from, place) else { return decided }
            case (false, false): return decided || holds(place, move.placed)
            case (false, true): break
            case (true, false):
                if holds(move.from, move.placed) {                        // not exchanged yet, or put back already
                    if !there { return try land(move.from, place) }
                    guard holds(place, move.hash) else { return decided }
                    if try !swap(move.from, place) {
                        try keep(place, move.to)
                        guard try land(move.from, place) else { return decided }
                        break
                    }
                }
                try keep(move.from, move.to)
            }
        } else if !kept {
            guard waiting else { return true }                            // the file is gone, which is what the step wanted
            guard holds(move.from, move.hash) else { return decided }
            try keep(move.from, move.to)
        }
        if decided || holds(move.to, move.hash) { return true }
        try putBack(move, at: move.to)
        return false
    }

    /// The step doesn't happen after all. project.json and the log are still the old ones.
    private func abandon(_ journal: Journal) throws {
        for move in journal.moves where move.from.hasPrefix(".gametools/staging/") {
            // Nobody was told, and staging is cleared soon. So the new content is kept as a copy, which takes no space on APFS.
            let from = rootPath + "/" + move.from, copy = rootPath + "/.gametools/removed/unplaced-\(UUID().uuidString)"
            guard try Disk.item(from) != nil else { continue }
            do { try FileManager.default.copyItem(atPath: from, toPath: copy) } catch {
                throw CommandError("disk.failed", "Could not keep \((move.from as NSString).lastPathComponent): \(error.localizedDescription)")
            }
            try Disk.syncTree(copy)
        }
        for folder in folders(journal) { try? Disk.sync(rootPath + "/" + folder) }
        guard unlink(journalPath) == 0 || errno == ENOENT else { throw Disk.failure("finish", journalPath) }
        try Disk.sync(rootPath + "/.gametools", full: true)
        unfinished = false
        promised = false
        checkpoint("abandoned")
    }

    private func folders(_ journal: Journal) -> Set<String> {
        Set(journal.moves.flatMap { [$0.from, $0.to, $0.through].compactMap { $0 } }.map { ($0 as NSString).deletingLastPathComponent })
    }

    /// Finishes an interrupted export when every part is still there and nothing is in the way. Otherwise takes all of it back.
    private func recoverExport(_ moves: [Move], _ hashes: [String]) throws {
        func isOurs(_ path: String, _ hash: String) -> Bool { (try? FileHash.sha256(path: rootPath + "/" + path, cache: &cache, allowLinks: false)) == hash }
        var landed: [Move] = [], waiting: [Move] = []
        for (move, hash) in zip(moves, hashes) {
            try checkLinks(move.from)
            try checkLinks((move.to as NSString).deletingLastPathComponent)
            if isOurs(move.to, hash) { landed.append(move) }
            else if try isOurs(move.from, hash) && Disk.item(rootPath + "/" + move.to) == nil { waiting.append(move) }
        }
        if landed.count + waiting.count == moves.count {
            for move in waiting {
                let folder = (move.to as NSString).deletingLastPathComponent
                for path in ["Exports", folder] { try Disk.makeFolder(rootPath + "/" + path) }
                guard try Disk.moveNew(rootPath + "/" + move.from, rootPath + "/" + move.to) else {
                    // Taken this very moment. The journal is still there, so look at everything again.
                    return try recoverExport(moves, hashes)
                }
                checkpoint("recovered move")
            }
            return
        }
        // Kept, not deleted. What still waits in staging is cleared there.
        for move in landed {
            _ = try Disk.moveNew(rootPath + "/" + move.to, rootPath + "/.gametools/removed/unplaced-\(UUID().uuidString)")
            checkpoint("taken back")
        }
        try Disk.sync(rootPath + "/.gametools/removed")
    }

    private func finish(_ journal: Journal) throws {
        for folder in folders(journal) {
            let path = rootPath + "/" + folder
            if try Disk.item(path) != nil { try Disk.sync(path) }
        }
        if let manifest = journal.manifest, let log = journal.log {
            try Disk.replaceFile(rootPath + "/project.json", with: Data(manifest.utf8), temporary: rootPath + "/.gametools/project.json.new", full: false)
            checkpoint("manifest")
            try Disk.replaceFile(rootPath + "/.gametools/log.json", with: Data(log.utf8), temporary: rootPath + "/.gametools/log.json.new", full: false)
        }
        // Until this returns, the journal can still repeat everything above.
        try Disk.sync(rootPath + "/.gametools", full: true)
        checkpoint("log")
        guard unlink(journalPath) == 0 || errno == ENOENT else { throw Disk.failure("finish", journalPath) }
        checkpoint("done")
    }

    /// The first try. Nothing may be in the way.
    private func apply(_ move: Move) throws {
        let from = rootPath + "/" + move.from, to = rootPath + "/" + move.to
        guard let item = try Disk.item(from) else { throw CommandError("file.missing", "\((move.from as NSString).lastPathComponent) disappeared.") }
        if let other = try Disk.item(to), other.inode == item.inode, other.device == item.device {
            // Only the case or accent form of the name changes.
            guard Darwin.rename(from, to) == 0 else { throw Disk.failure("rename", from) }
        } else if try !Disk.moveNew(from, to) {
            throw CommandError("asset.exists", "\((move.to as NSString).lastPathComponent) already exists.", next: "Choose another name.")
        }
        if let now = try? Disk.item(to) { cache.moved(from: item, to: now) }
    }

    /// After a crash: do the move unless it was done already. `hash` is what belongs at `to`, when it is an asset.
    /// false when another program took the place before the move could happen. Then the step must not happen.
    private func repeatMove(_ move: Move, _ hash: String?, _ decided: Bool) throws -> Bool {
        let from = rootPath + "/" + move.from, to = rootPath + "/" + move.to
        guard let item = try Disk.item(from) else { return true }   // done
        if let other = try Disk.item(to), other.inode == item.inode, other.device == item.device {
            guard Darwin.rename(from, to) == 0 else { throw Disk.failure("rename", from) }
            return true
        }
        if try land(move.from, move.to) { return true }
        // Both places are filled. The content says whether `to` is ours and `from` is something newer, or the other way round.
        if !decided, let hash, !holds(move.to, hash), holds(move.from, hash) { return false }
        if ProjectPath.isStaged(move.from) { try setAside(move.from) }
        return true
    }

    /// A move failed. Put the earlier ones back and drop the journal.
    private func takeBack(_ done: [Move]) throws {
        unfinished = true   // if this fails too, the next step finishes the journal first
        for move in done.reversed() {
            if move.hash != nil { try putBack(move, at: move.to); continue }
            // Only an export comes here. Any other step without a hash, such as a rename, is a single move: when it fails nothing has
            // moved, and after it nothing can fail. So a refused rename never waits in the journal.
            guard try Disk.moveNew(rootPath + "/" + move.to, rootPath + "/" + move.from) else { return }
        }
        guard unlink(journalPath) == 0 else { refused = true; return }
        unfinished = false
    }
}
