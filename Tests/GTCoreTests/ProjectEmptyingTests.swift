import Darwin
import Foundation
import Synchronization
import Testing
@testable import GTCore

/// Emptying .gametools/removed: what goes, what stays, and what the history offers afterwards.
@Suite struct ProjectEmptyingTests {
    /// A project in a temporary folder that goes away with the test.
    private final class Desk: Sendable {
        let folder: URL, store: ProjectStore
        let hook: @Sendable ((@Sendable (String) -> Void)?) -> Void
        init() async throws {
            let given = FileManager.default.temporaryDirectory.appending(path: "gt-empty-\(UUID().uuidString)", directoryHint: .isDirectory)
            await (try ProjectStore.create(at: given)).close()
            let action = Mutex<(@Sendable (String) -> Void)?>(nil), box = Box(action)
            store = try await ProjectStore.open(at: given, checkpoint: { point in box.call(point) })
            folder = store.root   // the real path
            hook = { box.set($0) }
        }
        deinit { try? FileManager.default.removeItem(at: folder) }
        func at(_ path: String) -> URL { folder.appending(path: path) }
        var removed: URL { at(".gametools/removed") }
        func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: removed.path).sorted() }
        func staged(_ text: String) async throws -> URL {
            let url = try await store.stagingFolder().appending(path: "x.kind", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url.appending(path: "deep"), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url.appending(path: "deep/part"))
            return url
        }
        func add(_ name: String, _ caller: Caller = .hand) async throws -> Asset {
            try await store.add(staged: staged(name), name: name, kind: "k", tool: "t", origin: nil, caller: caller)
        }
        func text(_ asset: Asset) throws -> String { try String(contentsOf: folder.appending(path: asset.path + "/deep/part"), encoding: .utf8) }
        func steps() async -> [String] { await store.history().map { ($0.isUndone ? "-" : "") + $0.name } }
    }
    private final class Box: Sendable {
        private let action: Mutex<(@Sendable (String) -> Void)?>
        init(_ action: consuming Mutex<(@Sendable (String) -> Void)?>) { self.action = action }
        func set(_ new: (@Sendable (String) -> Void)?) { action.withLock { $0 = new } }
        func call(_ point: String) { action.withLock { $0 }?(point) }
    }
    private func code(_ body: () async throws -> Void) async -> String? {
        do { try await body(); return nil } catch { return (error as? CommandError)?.code ?? "\(error)" }
    }

    /// What is told before is exactly what happens, and what stays in the history works, also after opening again.
    @Test func onlyStepsThatStillWorkStay() async throws {
        let desk = try await Desk(), store = desk.store
        #expect(await !store.hasRemovedItems())
        #expect(try await store.removedItems() == RemovedItems(count: 0, bytes: 0, steps: []))
        let one = try await desk.add("One"), two = try await desk.add("Two", .agent)
        _ = try await store.replace(one.id, staged: desk.staged("One, better"), origin: nil, caller: .hand)
        try await store.remove(two.id, caller: .agent)
        _ = try await store.rename(one.id, to: "Uno", caller: .hand)
        let three = try await desk.add("Three")
        _ = try await store.rename(three.id, to: "Tre", caller: .hand)
        _ = try await desk.add("Four")
        _ = try await store.undo()
        _ = try await store.undo()
        #expect(await desk.steps() == ["Add One", "Add Two (agent)", "Replace One", "Remove Two (agent)", "Rename One to Uno", "Add Three", "-Rename Three to Tre", "-Add Four"])
        try Data("1234567".utf8).write(to: desk.removed.appending(path: "unplaced-x"))   // work that was in the way of something newer
        try Data().write(to: desk.removed.appending(path: ".DS_Store"))

        let items = try await store.removedItems()
        #expect(items.count == 4 && items.bytes == 3 + 3 + 4 + 7)
        #expect(items.steps.map(\.name) == ["Add One", "Add Two (agent)", "Replace One", "Remove Two (agent)", "Add Four"])
        #expect(await store.hasRemovedItems())
        try await store.emptyRemoved(items)
        #expect(try desk.names().isEmpty)
        #expect(await !store.hasRemovedItems())
        let left = ["Rename One to Uno", "Add Three", "-Rename Three to Tre"]
        #expect(await desk.steps() == left)
        let uno = try await store.asset("Uno"), drei = try await store.asset("Three")
        #expect(try desk.text(uno) == "One, better" && desk.text(drei) == "Three")

        await store.close()
        let again = try await ProjectStore.open(at: desk.folder)
        #expect(await again.history().map { ($0.isUndone ? "-" : "") + $0.name } == left)
        #expect(try await again.redo() == "Rename Three to Tre")
        #expect(try await again.redo() == nil)
        for name in ["Rename Three to Tre", "Add Three", "Rename One to Uno"] { #expect(try await again.undo() == name) }
        #expect(try await again.undo() == nil)
        let all = await again.assets()
        #expect(try all.map(\.name) == ["One"] && desk.text(all[0]) == "One, better")
        for _ in 0..<3 { #expect(try await again.redo() != nil) }
        await again.close()
    }

    /// The yes was for what the question named.
    @Test func nothingGoesWhenItIsNotWhatWasShown() async throws {
        let desk = try await Desk(), store = desk.store, one = try await desk.add("One")
        try await store.remove(one.id, caller: .hand)
        let shown = try await store.removedItems(), before = await desk.steps()
        let two = try await desk.add("Two")
        try await store.remove(two.id, caller: .agent)
        #expect(await code { try await store.emptyRemoved(shown) } == "approval.changed")
        #expect(try desk.names().count == 2)
        #expect(await desk.steps() == before + ["Add Two", "Remove Two (agent)"])
        try await store.emptyRemoved(store.removedItems())
        #expect(try desk.names().isEmpty)
        #expect(await desk.steps().isEmpty)
        await store.close()
        #expect(await code { _ = try await store.removedItems() } == "project.closed")
    }

    /// A step that waits in the journal is finished first. When that is not possible, nothing is deleted.
    @Test func neverWhileAJournalWaits() async throws {
        let desk = try await Desk(), store = desk.store, one = try await desk.add("One")
        _ = try await store.replace(one.id, staged: desk.staged("Two"), origin: nil, caller: .hand)
        await store.close()
        // Another program's journal, or one that is damaged.
        try Data("{".utf8).write(to: desk.at(".gametools/journal.json"))
        #expect(await code { _ = try await ProjectStore.open(at: desk.folder) } == "project.journalUnreadable")
        #expect(try desk.names().count == 1)
        try FileManager.default.removeItem(at: desk.at(".gametools/journal.json"))
        let again = try await ProjectStore.open(at: desk.folder), shown = try await again.removedItems()
        try Data("{".utf8).write(to: desk.at(".gametools/journal.json"))
        #expect(await code { try await again.emptyRemoved(shown) } == "project.journalUnreadable")
        #expect(try desk.names().count == 1)
        #expect(await again.history().count == 2)
        try FileManager.default.removeItem(at: desk.at(".gametools/journal.json"))
        #expect(try await again.undo() != nil)
        await again.close()
    }

    /// When the shorter history can't be written, everything is still there.
    @Test func withoutANewHistoryNothingIsDeleted() async throws {
        let desk = try await Desk(), store = desk.store, one = try await desk.add("One")
        try await store.remove(one.id, caller: .hand)
        let shown = try await store.removedItems(), block = desk.at(".gametools/log.json.new")
        try FileManager.default.createDirectory(at: block, withIntermediateDirectories: false)
        #expect(await code { try await store.emptyRemoved(shown) } == "disk.failed")
        #expect(try desk.names().count == 1)
        #expect(await desk.steps() == ["Add One", "Remove One"])
        try FileManager.default.removeItem(at: block)
        #expect(try await store.undo() == "Remove One")
        #expect(try desk.text(one) == "One")
    }

    /// A link in the folder goes, what it leads to stays. A folder that is itself a link is not emptied.
    @Test func neverThroughALink() async throws {
        let desk = try await Desk(), store = desk.store, one = try await desk.add("One")
        let outside = desk.at("Outside"), file = outside.appending(path: "file")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("theirs".utf8).write(to: file)
        try await store.remove(one.id, caller: .hand)
        let kept = desk.removed.appending(path: try #require(desk.names().first))
        for place in [desk.removed.appending(path: "folder"), desk.removed.appending(path: "gone"), kept.appending(path: "deep/link"), kept.appending(path: "file")] {
            let to = switch place.lastPathComponent { case "file": file; case "gone": desk.at("nothing"); default: outside }
            try FileManager.default.createSymbolicLink(at: place, withDestinationURL: to)
        }
        // Someone exchanges folders for links while the emptying runs.
        for name in ["a", "b"] { try FileManager.default.createDirectory(at: desk.removed.appending(path: name + "/deep"), withIntermediateDirectories: true) }
        let swapped = Mutex(false), removed = desk.removed
        desk.hook { point in
            guard point == "deleted 1", !swapped.withLock({ let was = $0; $0 = true; return was }) else { return }
            for name in ["a/deep", "b"] {
                do { try FileManager.default.removeItem(at: removed.appending(path: name)) } catch { continue }   // gone already
                try? FileManager.default.createSymbolicLink(at: removed.appending(path: name), withDestinationURL: outside)
            }
        }
        try await store.emptyRemoved(store.removedItems())
        #expect(swapped.withLock { $0 })
        #expect(try desk.names().isEmpty && FileManager.default.contentsOfDirectory(atPath: outside.path) == ["file"])
        #expect(try String(contentsOf: file, encoding: .utf8) == "theirs")

        desk.hook(nil)
        try FileManager.default.removeItem(at: desk.removed)
        try FileManager.default.createSymbolicLink(at: desk.removed, withDestinationURL: outside)
        #expect(await !store.hasRemovedItems())
        #expect(await code { _ = try await store.removedItems() } == "project.unsafePath")
        #expect(await code { try await store.emptyRemoved(RemovedItems(count: 1, bytes: 6, steps: [])) } != nil)
        #expect(try String(contentsOf: file, encoding: .utf8) == "theirs")
    }

    /// Folders without write permission go too. What really can't be deleted is named, and doesn't keep the rest.
    @Test func whatCannotBeDeletedIsNamed() async throws {
        let desk = try await Desk(), store = desk.store
        for name in ["a", "b", "c"] {
            let folder = desk.removed.appending(path: name + "/deep")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(name.utf8).write(to: folder.appending(path: "file " + name))
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        }
        let locked = desk.removed.appending(path: "b/deep/file b")
        #expect(chflags(locked.path, UInt32(UF_IMMUTABLE)) == 0)   // "Locked" in Finder
        defer { chflags(locked.path, 0) }
        do { try await store.emptyRemoved(store.removedItems()); Issue.record("no error") } catch {
            #expect((error as? CommandError)?.message.contains("file b") == true, "\(error)")
        }
        #expect(try desk.names() == ["b"])
        chflags(locked.path, 0)
        try await store.emptyRemoved(store.removedItems())
        #expect(try desk.names().isEmpty)
    }

    /// Everything of a job stays: one that runs, one that waits, and the files of one that was stopped.
    @Test func jobsKeepTheirFiles() async throws {
        let bench = try await JobBench()
        let store = try await ProjectStore.create(at: bench.root)
        let source = try await store.stagingFolder().appending(path: "s.kind")
        try Data("source".utf8).write(to: source)
        let asset = try await store.add(staged: source, name: "S", kind: "k", tool: "t", origin: nil, caller: .hand)
        let running = try await bench.center.start(dummyRequest(["seconds": 1.5], sources: [AssetSource(asset: asset.id, sha256: asset.sha256, role: "material")])).id
        try await bench.wait(running) { $0.state == .running }
        let waiting = try await bench.center.enqueue(dummyRequest(caller: .cli)).id
        // The run reads its source at the end, so the project still needs that. An older version goes.
        let other = try await store.stagingFolder().appending(path: "o.kind")
        try Data("other".utf8).write(to: other)
        let removed = try await store.add(staged: other, name: "O", kind: "k", tool: "t", origin: nil, caller: .hand)
        try await store.remove(removed.id, caller: .hand)
        try Data("checkpoint".utf8).write(to: bench.folder(waiting).output.appending(path: "checkpoint"))
        try await store.emptyRemoved(store.removedItems())
        #expect(await !store.hasRemovedItems())
        #expect(try await bench.center.jobs().map(\.state) == [.running, .waitingForApproval])
        #expect(try bench.folder(waiting).hasOutput)
        #expect(try await bench.wait(running).state == .done)
        #expect(try await bench.center.settle(into: store).count == 1)
        await store.close()
    }

    /// Only the app offers this. The command line and MCP know nothing of it.
    @Test func thereIsNoCommandForIt() async throws {
        #expect(!commandFakes.commands.contains { ($0.name + " " + $0.summary).localizedCaseInsensitiveContains("empty") })
        for word in ["empty", "project.empty", "project.emptyRemoved"] { #expect(commandFakes.command(word) == nil) }
    }
}
