import Darwin
import Foundation
import Testing
@testable import GTCore

/// Kills a separate process with SIGKILL while it saves, then opens the project here.
/// Package.swift has no helper target, so the helper is compiled from the same sources into a temporary folder.
@Suite(.serialized) final class ProjectCrashTests: Sendable {
    let folder: URL
    let helper: URL

    init() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "gt-crash-\(UUID().uuidString)", directoryHint: .isDirectory)
        helper = folder.appending(path: "helper")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let main = folder.appending(path: "main.swift")
        try Data(Self.program.utf8).write(to: main)
        let sources = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/GTCore").standardizedFileURL
        let files = try ["Contract", "Project"].flatMap { part in
            try FileManager.default.contentsOfDirectory(at: sources.appending(path: part), includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        }
        let compile = Process()
        compile.executableURL = URL(filePath: "/usr/bin/xcrun")
        compile.arguments = ["swiftc", "-swift-version", "6", "-target", "arm64-apple-macos27.0", "-module-name", "Helper", "-module-cache-path",
                             folder.appending(path: "cache").path, "-o", helper.path, main.path] + files.map(\.path)
        let status = try await offThread { [compile] in try compile.run(); compile.waitUntilExit(); return compile.terminationStatus }
        try #require(status == 0)
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    /// Random steps until killed. After each one it notes position and project.json hash, so the test knows the last finished state.
    static let program = #"""
    import Darwin
    import Foundation

    let root = URL(filePath: CommandLine.arguments[1]), note = CommandLine.arguments[2]
    let stopAt = CommandLine.arguments[3], operation = CommandLine.arguments[4]
    nonisolated(unsafe) var armed = false
    let two = ProcessInfo.processInfo.environment["TWO_MOVES"] != nil, theirs = ProcessInfo.processInfo.environment["THEIRS"]
    let store = try await ProjectStore.open(at: root, exchanges: !two, checkpoint: { point in
        // Another program saves in the last moment before the content is taken away.
        if armed, point == "journal", let theirs { try! Data("theirs".utf8).write(to: root.appending(path: theirs)) }
        if (armed || stopAt.hasPrefix("recover")) && point == stopAt.replacing("recover:", with: "") { kill(getpid(), SIGKILL); pause() }
    })
    let fd = open(note, O_WRONLY | O_CREAT | O_APPEND, 0o644)
    func say() async throws {
        let position = await store.log.position, hash = FileHash.sha256(await store.manifestData)
        let line = "\(position) \(hash)\n"
        _ = line.withCString { write(fd, $0, strlen($0)) }
    }
    func staged() async throws -> URL {
        let folder = try await store.stagingFolder().appending(path: "x.kind", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 0..<2 { try Data("\(UUID())".utf8).write(to: folder.appending(path: "part\(i)")) }
        return folder
    }
    func step(_ kind: String) async throws {
        let asset = await store.assets().randomElement()
        let name = "A\(UInt32.random(in: 0...UInt32.max))"
        switch kind {
        case "replace": if let asset { _ = try await store.replace(asset.id, staged: staged(), origin: nil, caller: .agent) }
        case "rename": if let asset { _ = try await store.rename(asset.id, to: name, caller: .hand) }
        case "remove": if let asset { try await store.remove(asset.id, caller: .cli) }
        case "accept":
            if let asset {
                try Data("\(UUID())".utf8).write(to: root.appending(path: asset.path + "/part0"))
                _ = try await store.acceptOutsideChange(asset.id, caller: .hand)
            }
        case "none": break   // only opening, which recovers
        case "empty": try await store.emptyRemoved(store.removedItems())
        case "undo": _ = try await store.undo()
        case "redo": _ = try await store.redo()
        case "export":
            // A folder and its origin file, which holds the folder's hash.
            let folder = try await staged(), note = folder.deletingLastPathComponent().appending(path: "note")
            try Data(FileHash.sha256(of: folder).utf8).write(to: note)
            let name = operation == "random" ? name : "X"
            _ = try await store.publishExport([(folder, name), (note, name + ".origin.json")], profile: "p")
        default: _ = try await store.add(staged: staged(), name: name, kind: "k", tool: "t", origin: nil, caller: .agent)
        }
    }
    try await say()
    if operation == "random" {
        // "accept" is left out: between the outside edit and the step the file is meant to look changed.
        while true { try await step(["add", "add", "replace", "replace", "rename", "remove", "undo", "undo", "redo", "export", "export"].randomElement()!); try await say() }
    }
    if operation == "emptying" {
        while true { try await step(["add", "add", "replace", "replace", "rename", "remove", "undo", "undo", "redo", "empty"].randomElement()!); try await say() }
    }
    armed = true
    try await step(operation)
    exit(9)
    """#

    private func start(_ project: URL, _ note: URL, stopAt: String = "-", operation: String = "random", twoMoves: Bool = false, theirs: String? = nil) throws -> Process {
        try? FileManager.default.removeItem(at: note)
        let child = Process()
        child.executableURL = helper
        child.arguments = [project.path, note.path, stopAt, operation]
        var environment = ProcessInfo.processInfo.environment
        if twoMoves { environment["TWO_MOVES"] = "1" }
        environment["THEIRS"] = theirs
        child.environment = environment
        try child.run()
        return child
    }

    private func notes(_ url: URL) -> [String] {
        // A line without its newline was cut off by the kill.
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
    }

    /// Opens the project and checks that it is whole. Returns position and manifest hash.
    @discardableResult private func check(_ project: URL, last: String?, _ label: String) async throws -> (position: Int, hash: String) {
        let store = try await ProjectStore.open(at: project)
        let position = await store.log.position, hash = FileHash.sha256(await store.manifestData)
        if let last {
            let parts = last.split(separator: " ")
            let old = Int(parts[0])!
            // Either the last finished state, or exactly one step away from it.
            #expect((old == position && parts[1] == hash) || abs(old - position) == 1, "\(label): \(last) became \(position) \(hash)")
        }
        let assets = await store.assets()
        for asset in assets { #expect(try await store.state(of: asset) == .current, "\(label): \(asset.path)") }
        let onDisk = try FileManager.default.contentsOfDirectory(atPath: project.appending(path: "Assets").path)
        #expect(Set(onDisk) == Set(assets.map { ($0.path as NSString).lastPathComponent }), "\(label)")
        #expect(!FileManager.default.fileExists(atPath: project.appending(path: ".gametools/journal.json").path), "\(label)")
        try checkExports(project, label)
        await store.close()
        return (position, hash)
    }

    /// Never a file without its origin, never an origin without its file, and each the one that belongs. Returns how many pairs.
    @discardableResult private func checkExports(_ project: URL, _ label: String) throws -> Int {
        let folder = project.appending(path: "Exports/p"), names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let origins = names.filter { $0.hasSuffix(".origin.json") }, files = names.filter { !$0.hasSuffix(".origin.json") }
        #expect(Set(origins) == Set(files.map { $0 + ".origin.json" }), "\(label)")
        for file in files {
            let hash = try? String(contentsOf: folder.appending(path: file + ".origin.json"), encoding: .utf8)
            #expect(try FileHash.sha256(of: folder.appending(path: file)) == hash, "\(label): \(file)")
        }
        return files.count
    }

    /// Everything the log promises can really be undone and redone.
    private func walkHistory(_ project: URL) async throws {
        let store = try await ProjectStore.open(at: project)
        let before = await store.manifestData
        var undone = 0
        while try await store.undo() != nil { undone += 1 }
        #expect(await store.assets().isEmpty)
        for _ in 0..<undone { #expect(try await store.redo() != nil) }
        #expect(await store.manifestData == before)
        await store.close()
    }

    @Test func randomKills() async throws {
        let note = folder.appending(path: "note")
        var kills = 0, ready = 0, finishedSteps = 0, interrupted = 0, exports = 0
        for round in 0..<10 {
            let project = folder.appending(path: "p\(round)")
            await (try ProjectStore.create(at: project)).close()
            for _ in 0..<25 {
                // One thread from start to end: waitUntilExit can hang when it is called from another thread than run().
                let killed = try await offThread { [self] in
                    let child = try start(project, note)
                    let deadline = ContinuousClock.now + .seconds(20)
                    while notes(note).isEmpty, child.isRunning, ContinuousClock.now < deadline { usleep(500) }
                    usleep(.random(in: 0...60_000))
                    kill(child.processIdentifier, SIGKILL)
                    child.waitUntilExit()
                    return child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL
                }
                #expect(killed)
                kills += 1
                let lines = notes(note)
                if !lines.isEmpty { ready += 1; finishedSteps += lines.count - 1 }
                if FileManager.default.fileExists(atPath: project.appending(path: ".gametools/journal.json").path) { interrupted += 1 }
                try await check(project, last: lines.last, "kill \(kills)")
            }
            try await walkHistory(project)
            exports += try checkExports(project, "round \(round)")
        }
        print("PROJECT CRASH TEST: \(kills) random kills, \(ready) after the first save was possible, \(interrupted) left a journal, \(finishedSteps) finished steps, \(exports) exports with their origin")
        #expect(kills == 250 && ready == kills && finishedSteps > 40 && exports > 0)   // how many depends on the disk and on what else the Mac does
    }

    @Test func killAtEveryPointOfASave() async throws {
        let note = folder.appending(path: "note")
        var kills = 0
        let all = ["add", "replace", "rename", "remove", "accept", "undo", "undo replace", "redo", "redo replace"]
        // On a volume that can't exchange two files, a replace takes two moves.
        for (operation, twoMoves) in all.map({ ($0, false) }) + ["replace", "undo replace", "redo replace"].map({ ($0, true) }) {
            let moves = switch operation { case "accept": 0; case "replace", "undo replace", "redo replace": 2; default: 1 }
            for point in ["staged", "journal"] + (0..<moves).map({ "move \($0 + 1)" }) + ["checked", "manifest", "log", "done"] {
                let project = folder.appending(path: "\(operation) \(point) \(twoMoves)")
                let store = try await ProjectStore.create(at: project)
                func file(_ text: String) async throws -> URL {
                    let url = try await store.stagingFolder().appending(path: "x.kind", directoryHint: .isDirectory)
                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                    try Data(text.utf8).write(to: url.appending(path: "part0"))
                    return url
                }
                let asset = try await store.add(staged: file("1"), name: "One", kind: "k", tool: "t", origin: nil, caller: .hand)
                if operation.hasSuffix(" replace") { _ = try await store.replace(asset.id, staged: file("2"), origin: nil, caller: .hand) }
                if operation.hasPrefix("redo") { _ = try await store.undo() }
                let old = await store.log.position
                await store.close()

                let child = try start(project, note, stopAt: point, operation: String(operation.split(separator: " ")[0]), twoMoves: twoMoves)
                child.waitUntilExit()
                try #require(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "\(operation) at \(point)")
                kills += 1
                // Then die again while recovering, before the open that has to work.
                if !["staged", "done"].contains(point) {
                    for second in ["recovered move", "manifest", "log"] where second != "recovered move" || moves > 0 {
                        let again = try start(project, note, stopAt: "recover:" + second, operation: "none", twoMoves: twoMoves)
                        again.waitUntilExit()
                        try #require(again.terminationReason == .uncaughtSignal, "recovery of \(operation) at \(second)")
                        kills += 1
                    }
                }
                let lands = point != "staged"
                if operation == "accept" && !lands {
                    let after = try await ProjectStore.open(at: project)
                    #expect(try await after.state(of: asset) == .changedOutside)
                    await after.close()
                } else {
                    let now = try await check(project, last: nil, "\(operation) at \(point)").position
                    #expect(now == old + (lands ? (operation.hasPrefix("undo") ? -1 : 1) : 0), "\(operation) at \(point)")
                }
            }
        }
        print("PROJECT CRASH TEST: \(kills) kills at fixed points")
    }

    /// Another program saved just before the content was taken away, and the process dies somewhere on the way back.
    /// Then it dies again while it recovers. The outside version always ends up in its place, and the step never happened.
    @Test func killWhileAnOutsideChangeGoesBack() async throws {
        let note = folder.appending(path: "note")
        var kills = 0
        for (operation, twoMoves) in [("replace", false), ("undo", false), ("redo", false), ("remove", false), ("replace", true), ("undo", true), ("redo", true)] {
            for point in ["journal", "move 1"] + (operation == "remove" ? [] : ["move 2", "putting back"]) {
                for second in ["", "putting back", "recovered move", "abandoned"] {
                    let label = "\(operation) at \(point), then \(second)\(twoMoves ? ", two moves" : "")"
                    let project = folder.appending(path: label)
                    let store = try await ProjectStore.create(at: project)
                    func file(_ text: String) async throws -> URL {
                        let url = try await store.stagingFolder().appending(path: "x.kind", directoryHint: .isDirectory)
                        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                        try Data(text.utf8).write(to: url.appending(path: "part0"))
                        return url
                    }
                    let asset = try await store.add(staged: file("1"), name: "One", kind: "k", tool: "t", origin: nil, caller: .hand)
                    if ["undo", "redo"].contains(operation) { _ = try await store.replace(asset.id, staged: file("2"), origin: nil, caller: .hand) }
                    if operation == "redo" { _ = try await store.undo() }
                    let old = await store.log.position, manifest = await store.manifestData
                    await store.close()

                    let child = try start(project, note, stopAt: point, operation: operation, twoMoves: twoMoves, theirs: asset.path + "/part0")
                    child.waitUntilExit()
                    try #require(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "\(label)")
                    kills += 1
                    if !second.isEmpty {
                        // Not every recovery passes this point. Then it runs to its end.
                        let again = try start(project, note, stopAt: "recover:" + second, operation: "none", twoMoves: twoMoves)
                        again.waitUntilExit()
                        if again.terminationReason == .uncaughtSignal { kills += 1 }
                    }
                    let after = try await ProjectStore.open(at: project)
                    #expect(await after.log.position == old, "\(label)")
                    #expect(await after.manifestData == manifest, "\(label)")
                    #expect((try? String(contentsOf: project.appending(path: asset.path + "/part0"), encoding: .utf8)) == "theirs", "\(label)")
                    #expect(try await after.state(of: asset) == .changedOutside, "\(label)")
                    #expect(!FileManager.default.fileExists(atPath: project.appending(path: ".gametools/journal.json").path), "\(label)")
                    // Saving still works from here.
                    _ = try await after.acceptOutsideChange(asset.id, caller: .hand)
                    try await after.remove(asset.id, caller: .hand)
                    _ = try await after.undo()
                    #expect(try await after.state(of: asset) == .current, "\(label)")
                    await after.close()
                }
            }
        }
        print("OUTSIDE CHANGE CRASH TEST: \(kills) kills")
    }

    /// Kills at every point of an export of two things, then again at every point of the recovery.
    /// "blocked": between the two, another program takes the second name, so the set has to go back.
    @Test func killAtEveryPointOfAnExport() async throws {
        let note = folder.appending(path: "note")
        func die(_ project: URL, _ point: String, _ operation: String) async throws -> Bool {
            try await offThread { [self] in
                let child = try start(project, note, stopAt: point, operation: operation)
                child.waitUntilExit()
                return child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL
            }
        }
        var kills = 0, finished = 0, reversed = 0
        for blocked in [false, true] {
            for point in ["staged", "journal", "move 1", "move 2", "log", "done"] where !blocked || ["journal", "move 1"].contains(point) {
                let recovery = switch (blocked, point) {
                case (_, "staged"), (_, "done"): [""]
                case (false, "journal"), (false, "move 1"): ["", "recovered move", "log"]
                case (true, "move 1"): ["", "taken back", "log"]
                default: ["", "log"]
                }
                for second in recovery {
                    let label = "export at \(point), \(blocked ? "blocked, " : "")then \(second)"
                    let project = folder.appending(path: label)
                    await (try ProjectStore.create(at: project)).close()
                    try #require(try await die(project, point, "export"), "\(label)")
                    kills += 1
                    let theirs = project.appending(path: "Exports/p/X.origin.json")
                    if blocked { try Data("theirs".utf8).write(to: theirs) }
                    if !second.isEmpty {
                        try #require(try await die(project, "recover:" + second, "none"), "\(label)")
                        kills += 1
                    }
                    if blocked {
                        // Killed twice: the other file goes away while the set is half taken back. Otherwise it is still there.
                        if second.isEmpty { await (try ProjectStore.open(at: project)).close() }
                        #expect(try String(contentsOf: theirs, encoding: .utf8) == "theirs", "\(label)")
                        try FileManager.default.removeItem(at: theirs)
                    }
                    try await check(project, last: nil, label)
                    let pairs = try checkExports(project, label)
                    // Nothing had moved yet and the place is free again, so that set can still be finished.
                    let freed = blocked && point == "journal" && !second.isEmpty
                    #expect(pairs == (freed || !blocked && point != "staged" ? 1 : 0), "\(label)")
                    if pairs == 1 { finished += 1 } else { reversed += 1 }
                }
            }
        }
        print("EXPORT SET CRASH TEST: \(kills) kills at fixed points, \(finished) sets finished, \(reversed) absent")
    }

    // MARK: Emptying the removed items

    /// Every step in the history can be undone and redone, wherever the history begins. Returns how many there are.
    @discardableResult private func walk(_ project: URL, _ label: String) async throws -> Int {
        let store = try await ProjectStore.open(at: project)
        let count = await store.history().count
        var undone = 0, redone = 0
        do {
            while try await store.redo() != nil {}
            let last = await store.manifestData
            while try await store.undo() != nil { undone += 1 }
            while try await store.redo() != nil { redone += 1 }
            #expect(await store.manifestData == last, "\(label)")
        } catch { Issue.record("\(label): \(error)") }
        #expect(undone == count && redone == count, "\(label)")
        await store.close()
        return count
    }

    /// Dies at every point of emptying. The history then offers only what works, the assets are whole, and the rest can still be emptied.
    @Test func killAtEveryPointOfEmptying() async throws {
        let note = folder.appending(path: "note"), outside = folder.appending(path: "outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("theirs".utf8).write(to: outside.appending(path: "file"))
        for point in ["emptying", "history", "deleted 1", "deleted 2", "deleted 3", "deleted 4", "emptied"] {
            let project = folder.appending(path: "empty at \(point)")
            let store = try await ProjectStore.create(at: project)
            func file(_ text: String) async throws -> URL {
                let url = try await store.stagingFolder().appending(path: "x.kind", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: url.appending(path: "deep"), withIntermediateDirectories: true)
                for path in ["part0", "deep/part1"] { try Data(text.utf8).write(to: url.appending(path: path)) }
                return url
            }
            func add(_ name: String) async throws -> Asset { try await store.add(staged: file(name), name: name, kind: "k", tool: "t", origin: nil, caller: .hand) }
            let one = try await add("One"), two = try await add("Two")
            _ = try await store.replace(one.id, staged: file("1b"), origin: nil, caller: .hand)
            try await store.remove(two.id, caller: .hand)
            _ = try await add("Three")                                             // the first that can still be undone
            _ = try await store.rename(one.id, to: "Uno", caller: .hand)
            _ = try await add("Four")
            _ = try await store.undo()                                             // its content is in .gametools/removed too
            try FileManager.default.createSymbolicLink(at: project.appending(path: ".gametools/removed/link"), withDestinationURL: outside)
            #expect(await store.history().count == 7)
            await store.close()

            let child = try start(project, note, stopAt: point, operation: "empty")
            child.waitUntilExit()
            try #require(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "\(point)")

            let label = "emptying at \(point)"
            let kept = try FileManager.default.contentsOfDirectory(atPath: project.appending(path: ".gametools/removed").path).count
            let gone = switch point { case "emptying", "history": 0; case "emptied": 4; default: Int(point.suffix(1))! }
            #expect(kept == 4 - gone, "\(label)")
            try await check(project, last: nil, label)
            #expect(try await walk(project, label) == (point == "emptying" ? 7 : 2), "\(label)")
            let again = try await ProjectStore.open(at: project)
            try await again.emptyRemoved(again.removedItems())
            #expect(await !again.hasRemovedItems(), "\(label)")
            await again.close()
            try await check(project, last: nil, label)
            #expect(try String(contentsOf: outside.appending(path: "file"), encoding: .utf8) == "theirs", "\(label)")
        }
    }

    /// Kills at random moments of a run that often empties the removed items.
    @Test func randomKillsWhileEmptying() async throws {
        let note = folder.appending(path: "note")
        var kills = 0, steps = 0, left = 0
        for round in 0..<4 {
            let project = folder.appending(path: "e\(round)")
            await (try ProjectStore.create(at: project)).close()
            for _ in 0..<20 {
                let killed = try await offThread { [self] in
                    let child = try start(project, note, operation: "emptying")
                    let deadline = ContinuousClock.now + .seconds(20)
                    while notes(note).isEmpty, child.isRunning, ContinuousClock.now < deadline { usleep(500) }
                    usleep(.random(in: 0...60_000))
                    kill(child.processIdentifier, SIGKILL)
                    child.waitUntilExit()
                    return child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL
                }
                #expect(killed)
                kills += 1; steps += max(notes(note).count - 1, 0)
                try await check(project, last: nil, "kill \(kills)")
                left += try await walk(project, "kill \(kills)")
            }
        }
        print("EMPTYING CRASH TEST: \(kills) random kills, \(steps) finished steps, \(left) steps left in the histories, all undone and redone")
        #expect(steps > 20 && left > 0)   // how many depends on the disk and on what else the Mac does
    }
}
