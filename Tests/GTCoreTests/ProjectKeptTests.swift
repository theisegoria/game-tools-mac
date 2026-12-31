import Darwin
import Foundation
import Testing
@testable import GTCore

/// What a person took back stays taken back, and work that lands in a file the project has put away is not lost in silence.
@Suite struct ProjectKeptTests {
    private final class Desk: Sendable {
        let folder: URL
        init() async throws {
            let given = FileManager.default.temporaryDirectory.appending(path: "gt-kept-\(UUID().uuidString)", directoryHint: .isDirectory)
            let store = try await ProjectStore.create(at: given)
            folder = store.root
            await store.close()
        }
        deinit { try? FileManager.default.removeItem(at: folder) }
        func open() async throws -> ProjectStore { try await ProjectStore.open(at: folder) }
        func at(_ path: String) -> URL { folder.appending(path: path) }
        func staged(_ store: ProjectStore, _ text: String, folder: Bool = false) async throws -> URL {
            let url = try await store.stagingFolder().appending(path: "x.kind")
            if folder { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
            try Data(text.utf8).write(to: folder ? url.appending(path: "part") : url)
            return url
        }
        func add(_ store: ProjectStore, _ name: String, _ caller: Caller = .hand, folder: Bool = false) async throws -> Asset {
            try await store.add(staged: staged(store, name, folder: folder), name: name, kind: "k", tool: "t", origin: nil, caller: caller)
        }
        func log(_ change: (inout [String: Any]) -> Void) throws {
            let url = at(".gametools/log.json")
            var log = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            var steps = try #require(log["steps"] as? [[String: Any]])
            for i in steps.indices { change(&steps[i]) }
            log["steps"] = steps
            try JSONSerialization.data(withJSONObject: log).write(to: url)
        }
    }
    private func code(_ body: () async throws -> Void) async -> String? {
        do { try await body(); return nil } catch { return (error as? CommandError)?.code ?? "\(error)" }
    }

    // MARK: Redo after someone else's undo

    @Test(arguments: [Caller.cli, .agent], [false, true]) func whatAPersonUndidStaysUndone(_ maker: Caller, _ reopened: Bool) async throws {
        let desk = try await Desk()
        var store = try await desk.open()
        func reopen() async throws { if reopened { await store.close(); store = try await desk.open() } }
        _ = try await desk.add(store, "One", maker)
        // Taken back by itself: its own business.
        #expect(try await store.undo(by: maker) != nil)
        try await reopen()
        #expect(await store.history().map(\.undoneBy) == [maker])
        #expect(try await store.redo(by: maker) != nil)
        #expect(await store.history().map(\.undoneBy) == [nil])
        // Taken back by a person.
        #expect(try await store.undo(by: .hand) != nil)
        try await reopen()
        #expect(await store.history().map(\.undoneBy) == [.hand])
        do { _ = try await store.redo(by: maker); Issue.record("redone") } catch {
            let error = CommandError(wrapping: error)
            #expect(error.code == "approval.required" && error.message.hasPrefix("A person undid the step \"Add One") && error.next?.hasPrefix("Redo it by hand") == true)
        }
        #expect(await store.assets().isEmpty)
        #expect(try await store.redo(by: .hand) != nil)
        // From here on it is as before.
        #expect(try await store.undo(by: maker) != nil)
        #expect(try await store.redo(by: maker) != nil)
        await store.close()
    }

    /// Several steps back: each one remembers who it was.
    @Test func everyStepRemembersWhoUndidIt() async throws {
        let desk = try await Desk(), store = try await desk.open()
        for name in ["One", "Two", "Three"] { _ = try await desk.add(store, name, .agent) }
        _ = try await store.undo(by: .agent)
        _ = try await store.undo(by: .hand)
        _ = try await store.undo(by: .hand)
        #expect(await store.history().map(\.undoneBy) == [.hand, .hand, .agent])
        #expect(await code { _ = try await store.redo(by: .agent) } == "approval.required")
        _ = try await store.redo(by: .hand)
        #expect(await code { _ = try await store.redo(by: .agent) } == "approval.required")
        _ = try await store.redo(by: .hand)
        #expect(try await store.redo(by: .agent) == "Add Three (agent)")
        await store.close()
    }

    /// A log from before this was written down doesn't say who it was, so it counts as a person.
    @Test func anOldLogCountsAsAPerson() async throws {
        let desk = try await Desk()
        var store = try await desk.open()
        _ = try await desk.add(store, "One", .agent)
        _ = try await store.undo(by: .agent)
        await store.close()
        try desk.log { $0["undoneBy"] = nil; $0["kept"] = nil }
        store = try await desk.open()
        #expect(await store.history().map(\.undoneBy) == [.hand])
        #expect(await code { _ = try await store.redo(by: .agent) } == "approval.required")
        #expect(try await store.redo(by: .hand) != nil)
        await store.close()
    }

    /// The same through a command, which says so beforehand too.
    @Test func aCommandSaysItNeedsAPerson() async throws {
        let b = try CommandBench()
        try #require(await b.cli("project", "init", b.project.path).code == 0)
        let file = try b.write("in/Hello.note", "hi")
        func run(_ name: String, _ caller: Caller, _ input: JSONValue = [:], dryRun: Bool = false) async -> CommandAnswer {
            await b.host().execute(name, input: input, caller: caller, dryRun: dryRun)
        }
        #expect(await run("asset.import", .agent, ["file": .string(file.path)]).ok)
        for (undoer, free) in [(Caller.agent, true), (.hand, false)] {
            #expect(await run("project.undo", undoer).ok)
            let dry = await run("project.redo", .agent, dryRun: true)
            #expect(dry.ok && dry.warnings.contains { $0.contains("needs a person's approval") } == !free, "\(undoer)")
            #expect(await run("project.redo", .agent).error?.code == (free ? nil : "approval.required"), "\(undoer)")
        }
        #expect(await run("project.redo", .hand).ok)
    }

    // MARK: Written to after it was put away

    enum Case: String, CaseIterable { case replace, remove, undoAdd, undoReplace, redoReplace }

    /// A program had the file open, and writes only when the step is long done. The next step or the next opening tells of it, once.
    @Test(arguments: Case.allCases, [false, true]) func aLateWriteIsTold(_ what: Case, _ isFolder: Bool) async throws {
        for reopened in [false, true] {
            let desk = try await Desk()
            var store = try await desk.open()
            let asset = try await desk.add(store, "One", folder: isFolder)
            let file = desk.at(asset.path + (isFolder ? "/part" : ""))
            func replace() async throws { _ = try await store.replace(asset.id, staged: desk.staged(store, "Two", folder: isFolder), origin: nil, caller: .hand) }
            if [.undoReplace, .redoReplace].contains(what) { try await replace() }
            if what == .redoReplace { _ = try await store.undo() }
            let fd = open(file.path, O_WRONLY)
            try #require(fd >= 0)
            switch what {
            case .replace: try await replace()
            case .remove: try await store.remove(asset.id, caller: .hand)
            case .undoAdd, .undoReplace: _ = try await store.undo()
            case .redoReplace: _ = try await store.redo()
            }
            // A new step would drop an undone one from the history, and with it what is known of its content.
            if ![.undoAdd, .undoReplace].contains(what) { _ = try await desk.add(store, "Quiet") }
            #expect(await store.takeNotices().isEmpty)
            #expect(pwrite(fd, "their work", 10, 0) == 10)
            close(fd)
            if reopened { await store.close(); store = try await desk.open() } else {
                try await Task.sleep(for: .milliseconds(30))   // the look before a step is skipped when the last one was a moment ago
                _ = try await desk.add(store, "Next")
            }
            let told = await store.takeNotices(), text = try #require(told.first, "\(what)")
            #expect(told.count == 1 && text.contains("wrote to One") && text.hasSuffix("."), "\(told)")
            let path = try #require(text.split(separator: " ").last).dropLast()
            #expect(try String(contentsOf: desk.at(String(path) + (isFolder ? "/part" : "")), encoding: .utf8) == "their work")
            #expect(await store.takeNotices().isEmpty)
            // The step after it writes down that it was told. Until then another program would hear it too.
            _ = try await desk.add(store, "Last")
            #expect(await store.takeNotices().isEmpty)
            await store.close()
            store = try await desk.open()
            #expect(await store.takeNotices().isEmpty)
            await store.close()
        }
    }

    /// Only new content counts. Finder's own file, a new date and an old log say nothing.
    @Test func whatIsNoNewContentIsNotTold() async throws {
        let desk = try await Desk()
        var store = try await desk.open()
        let one = try await desk.add(store, "One", folder: true), two = try await desk.add(store, "Two")
        for asset in [one, two] { try await store.remove(asset.id, caller: .hand) }
        let kept = try FileManager.default.contentsOfDirectory(atPath: desk.at(".gametools/removed").path).map { desk.at(".gametools/removed/" + $0) }
        for url in kept {
            let isFolder = url.hasDirectoryPath || FileManager.default.fileExists(atPath: url.appending(path: "part").path)
            if isFolder { try Data("x".utf8).write(to: url.appending(path: ".DS_Store")) }
            try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(60)], ofItemAtPath: isFolder ? url.appending(path: "part").path : url.path)
        }
        await store.close()
        store = try await desk.open()
        #expect(await store.takeNotices().isEmpty)
        await store.close()
        // Deleted by hand, or from a log without these notes: nothing to say, and undo still checks for itself.
        try desk.log { $0["kept"] = nil }
        for url in kept {
            let part = url.appending(path: "part")
            try Data("changed".utf8).write(to: FileManager.default.fileExists(atPath: part.path) ? part : url)
        }
        store = try await desk.open()
        #expect(await store.takeNotices().isEmpty)
        await store.close()
    }

    /// The command line gets it as a warning, whatever it asked for.
    @Test func aCommandCarriesTheWarning() async throws {
        let b = try CommandBench()
        try #require(await b.cli("project", "init", b.project.path).code == 0)
        let store = try await ProjectStore.open(at: b.project)
        let staged = try await store.stagingFolder().appending(path: "x.note")
        try Data("hi".utf8).write(to: staged)
        let asset = try await store.add(staged: staged, name: "Hello", kind: "note", tool: "fake", origin: nil, caller: .hand)
        let fd = open(b.project.appending(path: asset.path).path, O_WRONLY)
        try await store.remove(asset.id, caller: .hand)
        await store.close()
        #expect(await b.host().execute("asset.list", input: [:], caller: .agent).warnings.isEmpty)
        #expect(pwrite(fd, "new", 3, 0) == 3)
        close(fd)
        let answer = await b.host().execute("asset.list", input: [:], caller: .agent)
        #expect(answer.ok && answer.warnings.count == 1 && answer.warnings.first?.contains(".gametools/removed/") == true, "\(answer.warnings)")
        #expect(await b.cli("--project", b.project.path, "project", "undo").err.contains("warning: Another program wrote to Hello"))
    }
}
