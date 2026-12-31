import Darwin
import Foundation
import Synchronization
import Testing
@testable import GTCore

/// Another program saves an asset while a step takes its content away. The store stops at named points, so each moment is tried
/// on purpose and nothing depends on luck. One case at a time: each waits for the disk hundreds of times, and all of them together
/// would keep every thread of the other tests' tasks waiting.
@Suite(.serialized) struct ProjectRaceTests {
    enum Operation: String, CaseIterable, Sendable {
        case replace, undoReplace, redoReplace, remove, undoAdd, redoRemove
        var exchanges: Bool { [.replace, .undoReplace, .redoReplace].contains(self) }
    }
    /// A new file takes the old one's name, the file is opened and written, or it was opened long before.
    enum Way: String, CaseIterable, Sendable { case swapped, written, held }

    /// A project with one asset, "one" or "two" by the step that comes next. The hook is quiet until `arm`.
    final class Desk: Sendable {
        let folder: URL, isFolder: Bool, exchanges: Bool
        private let hook = Mutex<(@Sendable (String) -> Void)?>(nil)
        private let current = Mutex<ProjectStore?>(nil)
        var store: ProjectStore { current.withLock { $0! } }
        var place: String { "Assets/A.kind" }
        var file: URL { folder.appending(path: isFolder ? place + "/part" : place) }

        init(folder isFolder: Bool, exchanges: Bool = true) async throws {
            self.isFolder = isFolder
            self.exchanges = exchanges
            // The store's own form of the path: the temporary folder is usually behind a link.
            let store = try await ProjectStore.create(at: FileManager.default.temporaryDirectory.appending(path: "gt-race-\(UUID().uuidString)", directoryHint: .isDirectory))
            folder = store.root
            await store.close()
            try await open()
        }
        deinit { try? FileManager.default.removeItem(at: folder) }

        func open() async throws {
            let store = try await ProjectStore.open(at: folder, exchanges: exchanges, checkpoint: { [weak self] point in self?.hook.withLock { $0 }?(point) })
            current.withLock { $0 = store }
        }
        func arm(_ action: (@Sendable (String) -> Void)?) { hook.withLock { $0 = action } }
        func staged(_ text: String) async throws -> URL {
            let url = try await store.stagingFolder().appending(path: "x.kind")
            if isFolder { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
            try Data(text.utf8).write(to: isFolder ? url.appending(path: "part") : url)
            return url
        }
        /// Everything up to the step that is tested.
        func prepare(_ operation: Operation) async throws -> Asset {
            let asset = try await store.add(staged: staged("one"), name: "A", kind: "k", tool: "t", origin: nil, caller: .hand)
            if operation == .undoReplace || operation == .redoReplace { _ = try await store.replace(asset.id, staged: staged("two"), origin: nil, caller: .hand) }
            if operation == .redoRemove { try await store.remove(asset.id, caller: .hand) }
            if operation == .redoReplace || operation == .redoRemove { _ = try await store.undo() }
            return try await store.asset("A")
        }
        func run(_ operation: Operation, _ asset: Asset) async throws {
            switch operation {
            case .replace: _ = try await store.replace(asset.id, staged: staged("two"), origin: nil, caller: .hand)
            case .remove: try await store.remove(asset.id, caller: .hand)
            case .undoReplace, .undoAdd: _ = try await store.undo()
            case .redoReplace, .redoRemove: _ = try await store.redo()
            }
        }
        /// Saves as another program does. false when there was nothing to open.
        func save(_ text: String, _ way: Way, _ fd: Int32 = -1) -> Bool {
            let data = Data(text.utf8)
            func write(_ fd: Int32) -> Bool {
                guard fd >= 0 else { return false }
                return data.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, 0) == $0.count } && ftruncate(fd, off_t(data.count)) == 0
            }
            switch way {
            case .held: return write(fd)
            case .written:
                let fd = Darwin.open(file.path, O_RDWR)
                defer { close(fd) }
                return write(fd)
            case .swapped:
                let new = folder.appending(path: "new-\(UUID().uuidString)")
                guard (try? data.write(to: new)) != nil else { return false }
                if rename(new.path, file.path) == 0 { return true }
                unlink(new.path)
                return false
            }
        }
        func text() -> String? { try? String(contentsOf: file, encoding: .utf8) }
        /// What waits in .gametools, wherever it is.
        func kept() -> [String] {
            let all = FileManager.default.enumerator(at: folder.appending(path: ".gametools/removed"), includingPropertiesForKeys: [.isRegularFileKey])
            return (all?.allObjects as? [URL] ?? []).filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
                .compactMap { try? String(contentsOf: $0, encoding: .utf8) }.sorted()
        }
        var journal: Bool { FileManager.default.fileExists(atPath: folder.appending(path: ".gametools/journal.json").path) }
        func history() async -> [ProjectStep] { await store.history() }
    }

    private static let points = ["staged", "journal", "move 1", "move 2", "checked", "manifest", "log", "done"]

    /// The rule for all of it: what the other program saved is never gone, a refused step never happened, and only a write into a
    /// file that was already checked can end up in .gametools/removed.
    /// `exchanges` is false for a volume that can't exchange two files in one step.
    @Test(arguments: Operation.allCases, Way.allCases) func anOutsideSaveAtEveryPoint(_ operation: Operation, _ way: Way) async throws {
        for (isFolder, exchanges) in [(false, true), (true, true), (false, false), (true, false)] where exchanges || operation.exchanges {
            for point in Self.points where operation.exchanges || point != "move 2" {
                let label = "\(operation), \(way), \(isFolder ? "folder" : "file") at \(point)\(exchanges ? "" : ", two moves")"
                let desk = try await Desk(folder: isFolder, exchanges: exchanges), asset = try await desk.prepare(operation)
                let before = await desk.history(), manifest = try Data(contentsOf: desk.folder.appending(path: "project.json"))
                let fd = Darwin.open(desk.file.path, O_RDWR)
                defer { close(fd) }
                let saved = Mutex(false)
                desk.arm { [weak desk] now in if now == point, let desk { saved.withLock { $0 = desk.save("theirs", way, fd) } } }
                var error: CommandError?
                do { try await desk.run(operation, asset) } catch let e as CommandError { error = e }
                desk.arm(nil)
                let written = saved.withLock { $0 }

                // Before the content is taken away, every save must be noticed. After that, a path leads to the new content.
                let early = ["staged", "journal"].contains(point), beforeTheCheck = early || point.hasPrefix("move")
                #expect(!early || written, "\(label)")
                // Two moves leave the place empty for a moment. A file saved there then is newer than both.
                let exchanged = await desk.store.exchanges
                let inTheGap = operation.exchanges && point == "move 1" && way == .swapped && !exchanged
                #expect((error != nil) == (written && (early || way == .held && beforeTheCheck || inTheGap)), "\(label): \(String(describing: error))")
                if written {
                    if way == .held && !beforeTheCheck { #expect(desk.kept().contains("theirs"), "\(label)") } else { #expect(desk.text() == "theirs", "\(label)") }
                }
                #expect(!desk.journal, "\(label)")
                for _ in 0..<2 {   // also after the next open
                    let after = await desk.history()
                    if let error {
                        #expect(error.code == "asset.changedOutside" && after == before, "\(label)")
                        #expect(try Data(contentsOf: desk.folder.appending(path: "project.json")) == manifest, "\(label)")
                        #expect(desk.text() == "theirs", "\(label)")
                        #expect(try await desk.store.state(of: asset) == .changedOutside, "\(label)")
                    } else {
                        #expect(after != before, "\(label)")
                    }
                    await desk.store.close()
                    try await desk.open()
                }
                if error != nil {
                    // And the person can go on from there.
                    _ = try await desk.store.acceptOutsideChange(asset.id, caller: .hand)
                    try await desk.store.remove(asset.id, caller: .hand)
                    _ = try await desk.store.undo()
                    #expect(desk.text() == "theirs", "\(label)")
                }
                await desk.store.close()
            }
        }
    }

    /// Two saves in a row, the second while the first is put back. The newer one stays in place and the older one is kept.
    @Test(arguments: [Operation.replace, .undoReplace, .redoReplace, .remove, .undoAdd, .redoRemove], ["move 1", "putting back", "putting back, two moves"])
    func theNewerOutsideSaveWins(_ operation: Operation, _ moment: String) async throws {
        guard operation.exchanges || moment == "move 1" else { return }
        let second = moment.hasPrefix("putting") ? "putting back" : moment
        let desk = try await Desk(folder: false, exchanges: !moment.hasSuffix("two moves")), asset = try await desk.prepare(operation), before = await desk.history()
        desk.arm { [weak desk] now in
            if now == "journal" { _ = desk?.save("older", .swapped) }
            if now == second { _ = desk?.save("newer", .swapped) }
        }
        var code: String?
        do { try await desk.run(operation, asset) } catch { code = (error as? CommandError)?.code }
        desk.arm(nil)
        #expect(code == "asset.changedOutside")
        #expect(desk.text() == "newer" && desk.kept().contains("older") && !desk.journal)
        #expect(await desk.history() == before)
        await desk.store.close()
        try await desk.open()
        #expect(desk.text() == "newer")
        #expect(await desk.history() == before)
        await desk.store.close()
    }

    @Test(arguments: Operation.allCases) func aFileDeletedOutsideIsMissing(_ operation: Operation) async throws {
        let desk = try await Desk(folder: false), asset = try await desk.prepare(operation), before = await desk.history()
        desk.arm { [weak desk] now in if now == "journal", let desk { try? FileManager.default.removeItem(at: desk.file) } }
        var code: String?
        do { try await desk.run(operation, asset) } catch { code = (error as? CommandError)?.code }
        desk.arm(nil)
        #expect(code == (operation.exchanges ? "asset.missing" : "file.missing") && !desk.journal)
        #expect(await desk.history() == before)
        await desk.store.close()
    }

    // MARK: Journals found on disk

    /// The parts of a replace that was interrupted, in the form the store writes them.
    private func interrupted(_ desk: Desk, old: Bool) async throws -> (from: URL, to: URL, position: Int) {
        let asset = try await desk.prepare(.replace), new = try await desk.staged("two"), root = desk.folder.path(percentEncoded: false)
        let position = await desk.store.log.position
        var after = AssetRecord(asset)
        after.asset.sha256 = try FileHash.sha256(of: new)
        let step = Step(id: UUID().uuidString, kind: .replace, name: "Replace A", caller: .hand, before: AssetRecord(asset), after: after, keptHash: asset.sha256)
        var log = await desk.store.log, manifest = await desk.store.manifest
        log.steps.append(step); log.position += 1
        manifest.assets[asset.id] = after
        let from = ".gametools/staging/" + new.deletingLastPathComponent().lastPathComponent + "/" + new.lastPathComponent
        let moves: [[String: String]] = old
            ? [["from": desk.place, "to": step.oldPath], ["from": from, "to": desk.place]]
            : [["from": from, "to": step.oldPath, "through": desk.place, "hash": asset.sha256, "placed": after.asset.sha256]]
        let journal: [String: Any] = [
            "format": "gametools.journal", "schemaVersion": old ? 1 : 2, "moves": moves,
            "manifest": String(decoding: try manifest.data(), as: UTF8.self), "log": String(decoding: try JSONEncoder().encode(log), as: UTF8.self),
            "previousManifest": FileHash.sha256(await desk.store.manifestData),
        ]
        try JSONSerialization.data(withJSONObject: journal).write(to: desk.folder.appending(path: ".gametools/journal.json"))
        await desk.store.close()
        return (URL(filePath: root + "/" + from), URL(filePath: root + "/" + step.oldPath), position)
    }

    /// Written by the version before checked moves. It is finished as it was begun, whatever had moved already.
    @Test(arguments: [0, 1, 2], [false, true]) func anOlderJournalIsFinished(_ moved: Int, _ isFolder: Bool) async throws {
        let desk = try await Desk(folder: isFolder), (from, to, position) = try await interrupted(desk, old: true)
        let place = desk.folder.appending(path: desk.place), files = FileManager.default
        if moved > 0 { try files.moveItem(at: place, to: to) }
        if moved > 1 { try files.moveItem(at: from, to: place) }
        try await desk.open()
        #expect(desk.text() == "two" && desk.kept() == ["one"] && !desk.journal)
        #expect(await desk.store.log.position == position + 1)
        #expect(try await desk.store.undo() == "Replace A")
        #expect(desk.text() == "one")
        await desk.store.close()
    }

    /// The process died during an exchange, and another program had saved, or saves before the next open.
    @Test(arguments: ["untouched", "exchanged", "kept", "finished", "changed", "theirs out", "theirs kept", "theirs kept, newer there", "put back", "all gone",
                      "halfway", "theirs halfway", "halfway, newer there"], [false, true])
    func anInterruptedExchange(_ state: String, _ isFolder: Bool) async throws {
        let desk = try await Desk(folder: isFolder), (from, to, position) = try await interrupted(desk, old: false)
        let place = desk.folder.appending(path: desk.place), path = { (url: URL) in url.path(percentEncoded: false) }
        func write(_ text: String) { #expect(desk.save(text, .swapped)) }
        // Two moves instead of an exchange, stopped between them.
        if state.contains("halfway") {
            if state.contains("theirs") { write("theirs") }
            try FileManager.default.moveItem(at: place, to: to)
            if state.contains("newer") {
                if isFolder { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
                write("newer")
            }
        } else if state.contains("theirs") || state == "put back" { write("theirs") }
        if ["exchanged", "kept", "finished", "theirs out", "theirs kept", "theirs kept, newer there", "all gone"].contains(state), try !Disk.swap(path(from), path(place)) {
            let other = desk.folder.appending(path: "other")
            for (a, b) in [(from, other), (place, from), (other, place)] { try FileManager.default.moveItem(at: a, to: b) }
        }
        if ["kept", "finished", "theirs kept", "theirs kept, newer there"].contains(state) { try FileManager.default.moveItem(at: from, to: to) }
        if state == "changed" { write("theirs") }
        if state == "theirs kept, newer there" { write("newer") }
        if state == "all gone" { try FileManager.default.removeItem(at: from); write("newer") }

        try await desk.open()
        let lands = ["untouched", "exchanged", "kept", "finished", "halfway"].contains(state)
        #expect(desk.text() == (lands ? "two" : state.contains("newer") || state == "all gone" ? "newer" : "theirs"))
        #expect(await desk.store.log.position == position + (lands ? 1 : 0))
        #expect(await desk.store.log.steps.count == position + (lands ? 1 : 0))
        #expect(!desk.journal)
        // Nothing of value is gone: the new content is kept as well when the step could not happen.
        if lands { #expect(desk.kept() == ["one"]) }
        else if state == "theirs kept, newer there" { #expect(desk.kept() == ["theirs"]) }
        else if state == "halfway, newer there" { #expect(desk.kept() == ["one", "two"]) }
        else if state != "all gone" { #expect(desk.kept() == ["two"]) }
        let asset = try await desk.store.asset("A")
        #expect(try await desk.store.state(of: asset) == (lands ? .current : .changedOutside))
        await desk.store.close()
    }

    @Test func aBadExchangeIsRefused() async throws {
        let desk = try await Desk(folder: false)
        await desk.store.close()
        let good = ".gametools/staging/x/a", kept = ".gametools/removed/x-old"
        for (move, expected) in [
            (Move(from: good, to: kept, hash: "0", through: "../x", placed: "0"), "project.unsafePath"),
            (Move(from: good, to: kept, hash: "0", through: ".gametools/lock", placed: "0"), "project.unsafePath"),
            (Move(from: good, to: kept, hash: "0", through: "Assets/a"), "project.journalUnreadable"),
            (Move(from: good, to: "Assets/b", hash: "0", through: "Assets/a", placed: "0"), "project.journalUnreadable"),
            (Move(from: good, to: kept, hash: "0"), "project.journalUnreadable"),
        ] {
            let manifest = try String(contentsOf: desk.folder.appending(path: "project.json"), encoding: .utf8)
            try JSONEncoder().encode(Journal(moves: [move], manifest: manifest, log: "{}", previousManifest: "0")).write(to: desk.folder.appending(path: ".gametools/journal.json"))
            var code: String?
            do { _ = try await ProjectStore.open(at: desk.folder) } catch { code = (error as? CommandError)?.code }
            #expect(code == expected, "\(move)")
        }
        try FileManager.default.removeItem(at: desk.folder.appending(path: ".gametools/journal.json"))
    }
}
