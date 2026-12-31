import Darwin
import Foundation
import Synchronization
import Testing
@testable import GTCore

/// A project in a temporary folder that goes away with the test.
private final class Box: Sendable {
    let folder: URL
    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "gt-project-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    var manifest: URL { folder.appending(path: "project.json") }
    func at(_ path: String) -> URL { folder.appending(path: path) }
    func write(_ text: String, _ path: String) throws { try Data(text.utf8).write(to: at(path)) }
    func text(_ path: String) throws -> String { String(decoding: try Data(contentsOf: at(path)), as: UTF8.self) }
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: at(path).path) }
    /// project.json with one asset as an attacker or a bad merge could write it.
    func writeManifest(path: String, linked: Bool = false, version: Int = 1, sha: String = "0") throws {
        try write(#"{"format":"gametools.project","schemaVersion":\#(version),"id":"p","settings":{},"assets":[{"id":"a","name":"A","kind":"k","tool":"t","path":"\#(path)","sha256":"\#(sha)"\#(linked ? #","linked":true"# : "")}]}"#, "project.json")
    }
}

private func staged(_ store: ProjectStore, _ text: String, _ name: String = "file.ntex") async throws -> URL {
    let url = try await store.stagingFolder().appending(path: name)
    try Data(text.utf8).write(to: url)
    return url
}

private func stagedFolder(_ store: ProjectStore, _ files: [String: String], _ name: String = "x.pbrmaterial") async throws -> URL {
    let url = try await store.stagingFolder().appending(path: name, directoryHint: .isDirectory)
    for (path, text) in files {
        let file = url.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
    return url
}

private func add(_ store: ProjectStore, _ text: String, _ name: String, origin: Origin? = nil, caller: Caller = .hand) async throws -> Asset {
    try await store.add(staged: staged(store, text), name: name, kind: "texture", tool: "texture", origin: origin, caller: caller)
}

private func code(_ body: () async throws -> Void) async -> String? {
    do { try await body(); return nil } catch { return (error as? CommandError)?.code ?? "\(error)" }
}

@Suite struct ProjectStoreTests {
    @Test func createOpenAndLock() async throws {
        let box = try Box()
        let store = try await ProjectStore.create(at: box.folder)
        #expect(await code { _ = try await ProjectStore.open(at: box.folder) } == "project.locked")
        #expect(await code { _ = try await ProjectStore.create(at: box.folder) } == "project.exists")
        let first = try Data(contentsOf: box.manifest)
        await store.close()
        #expect(await code { _ = try await store.stagingFolder() } == "project.closed")
        let again = try await ProjectStore.open(at: box.folder)
        #expect(try Data(contentsOf: box.manifest) == first)
        await again.close()
        let empty = try Box()
        #expect(await code { _ = try await ProjectStore.open(at: empty.folder) } == "project.notFound")
        #expect(!empty.exists(".gametools"))
    }

    @Test(arguments: [("", ".gametools/\n"), ("build", "build\n.gametools/\n"), ("a\r\nb\r\n", "a\r\nb\r\n.gametools/\r\n"), ("/.gametools\n", "/.gametools\n")])
    func gitignoreKeepsItsContent(_ before: String, _ after: String) async throws {
        let box = try Box()
        if !before.isEmpty { try box.write(before, ".gitignore") }
        await (try ProjectStore.create(at: box.folder)).close()
        await (try ProjectStore.open(at: box.folder)).close()
        #expect(try box.text(".gitignore") == after)
    }

    @Test func everyStepUndoesAndRedoesAcrossReopen() async throws {
        let box = try Box()
        var store = try await ProjectStore.create(at: box.folder)
        var states = [try Data(contentsOf: box.manifest)]
        let origin = Origin(command: "texture.import", settings: ["a": .number(1.0), "b": 0.1])
        let brick = try await add(store, "one", "Brick", origin: origin, caller: .agent)
        #expect(try await store.asset("Brick") == brick)
        #expect(brick.path == "Assets/Brick.ntex")
        states.append(try Data(contentsOf: box.manifest))
        _ = try await store.replace(brick.id, staged: staged(store, "two"), origin: nil, caller: .cli)
        states.append(try Data(contentsOf: box.manifest))
        _ = try await store.rename(brick.id, to: "Stone", caller: .hand)
        #expect(!box.exists("Assets/Brick.ntex"))
        states.append(try Data(contentsOf: box.manifest))
        try box.write("three", "Assets/Stone.ntex")
        #expect(try await store.state(of: brick) == .changedOutside)
        #expect(await code { _ = try await store.undo() } == nil)   // a rename moves the file and loses nothing
        _ = try await store.redo()
        #expect(try box.text("Assets/Stone.ntex") == "three")
        try box.write("two", "Assets/Stone.ntex")
        try await store.remove(brick.id, caller: .hand)
        #expect(!box.exists("Assets/Stone.ntex"))
        states.append(try Data(contentsOf: box.manifest))

        let names = ["Add Brick (agent)", "Replace Brick (command line)", "Rename Brick to Stone", "Remove Stone"]
        #expect(await store.history().map(\.name) == names)
        for round in 0..<2 {
            for i in names.indices.reversed() {
                if round == 1 { await store.close(); store = try await ProjectStore.open(at: box.folder) }
                #expect(try await store.undo() == names[i])
                #expect(try Data(contentsOf: box.manifest) == states[i])
                for asset in await store.assets() { #expect(try await store.state(of: asset) == .current) }
            }
            #expect(try await store.undo() == nil)
            for i in names.indices {
                if round == 1 { await store.close(); store = try await ProjectStore.open(at: box.folder) }
                #expect(try await store.redo() == names[i])
                #expect(try Data(contentsOf: box.manifest) == states[i + 1])
            }
            #expect(try await store.redo() == nil)
        }
        _ = try await store.undo()
        _ = try await add(store, "new", "New")
        #expect(try await store.redo() == nil)
        #expect(await store.history().count == 4)
    }

    @Test func undoNeverDiscardsAnOutsideChange() async throws {
        let box = try Box()
        let store = try await ProjectStore.create(at: box.folder)
        let a = try await add(store, "one", "A")
        try box.write("outside", "Assets/A.ntex")
        #expect(await code { _ = try await store.undo() } == "asset.changedOutside")
        #expect(await code { _ = try await store.replace(a.id, staged: staged(store, "x"), origin: nil, caller: .hand) } == "asset.changedOutside")
        #expect(try box.text("Assets/A.ntex") == "outside")
        let accepted = try await store.acceptOutsideChange(a.id, caller: .agent)
        #expect(try await store.state(of: accepted) == .current)
        #expect(try await store.undo() == "Accept changes to A (agent)")
        #expect(try await store.state(of: a) == .changedOutside)
        _ = try await store.redo()
        // Removing keeps the changed file, and undo brings exactly that back.
        try box.write("again", "Assets/A.ntex")
        try await store.remove(a.id, caller: .hand)
        _ = try await store.undo()
        #expect(try box.text("Assets/A.ntex") == "again")
        // A foreign file in the old place blocks undo.
        try await store.remove(a.id, caller: .hand)
        try box.write("foreign", "Assets/a.ntex")
        #expect(await code { _ = try await store.undo() } == "asset.exists")
        #expect(try box.text("Assets/a.ntex") == "foreign")
    }

    /// Undone work stays on disk when a new step takes its place in the history.
    @Test func aNewStepKeepsUndoneContent() async throws {
        let box = try Box(), store = try await ProjectStore.create(at: box.folder)
        func kept() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: box.at(".gametools/removed").path).map { try box.text(".gametools/removed/" + $0) }.sorted()
        }
        let a = try await add(store, "one", "A")
        _ = try await store.replace(a.id, staged: staged(store, "hours of work"), origin: nil, caller: .hand)
        _ = try await add(store, "more work", "B")
        _ = try await store.undo(); _ = try await store.undo()
        #expect(try kept() == ["hours of work", "more work"])
        _ = try await add(store, "from an agent", "C", caller: .agent)
        #expect(try await store.redo() == nil)
        #expect(try kept() == ["hours of work", "more work"])
        await store.close()
        await (try ProjectStore.open(at: box.folder)).close()
        #expect(try kept() == ["hours of work", "more work"])
    }

    /// A Git pull or an edit by hand while the project is open. Saving goes on, and both sides stay.
    @Test func outsideEditOfTheManifestIsTakenOver() async throws {
        let box = try Box(), store = try await ProjectStore.create(at: box.folder)
        let a = try await add(store, "one", "A")
        let edited = try box.text("project.json").replacingOccurrences(of: #""settings" : {"#, with: #""note" : 1, "settings" : {"#)
        try box.write(edited, "project.json")
        #expect(await code { _ = try await add(store, "x", "X") } == nil)
        #expect(try box.text("project.json").contains(#""note" : 1"#))
        // An asset of someone else, seen before any write.
        try box.write("theirs", "Assets/T.ntex")
        let hash = try FileHash.sha256(of: box.at("Assets/T.ntex"))
        let more = try box.text("project.json").replacingOccurrences(of: #""assets" : ["#, with: #""assets" : [{"id":"t","name":"T","kind":"texture","tool":"texture","path":"Assets/T.ntex","sha256":"\#(hash)"},"#)
        try box.write(more, "project.json")
        #expect(await store.assets().map(\.name) == ["A", "T", "X"])
        #expect(try await store.asset("T").id == "t")
        // Our own steps can still be undone, and nothing of theirs goes with them.
        #expect(try await store.undo() == "Add X")
        #expect(await store.assets().map(\.name) == ["A", "T"])
        #expect(try box.text("project.json").contains(#""note" : 1"#))
        _ = try await store.replace(a.id, staged: staged(store, "two"), origin: nil, caller: .hand)
        await store.close()
        let again = try await ProjectStore.open(at: box.folder)
        #expect(await again.assets().map(\.name) == ["A", "T"])
        #expect(try box.text("Assets/T.ntex") == "theirs" && box.text("Assets/A.ntex") == "two")
        await again.close()
    }

    /// A pull that also brought a new version of the file. The first save must not cover it up.
    @Test func aPulledVersionIsNotReplacedUnseen() async throws {
        for step in ["replace", "rename", "remove"] {
            let box = try Box(), store = try await ProjectStore.create(at: box.folder)
            let a = try await add(store, "mine", "A")
            func write() async throws {
                switch step {
                case "replace": _ = try await store.replace(a.id, staged: staged(store, "edited"), origin: nil, caller: .hand)
                case "rename": _ = try await store.rename(a.id, to: "B", caller: .hand)
                default: try await store.remove(a.id, caller: .hand)
                }
            }
            try box.write("pulled", "Assets/A.ntex")
            let pulled = try box.text("project.json").replacingOccurrences(of: a.sha256, with: FileHash.sha256(of: box.at("Assets/A.ntex")))
            try box.write(pulled, "project.json")
            #expect(await code { try await write() } == "asset.changedOutside", "\(step)")
            #expect(try box.text("Assets/A.ntex") == "pulled" && box.text("project.json") == pulled)
            // Now the caller can see the new version. Going on is a decision, and undo brings it back.
            #expect(try await store.asset(a.id).sha256 != a.sha256)
            #expect(await code { try await write() } == nil, "\(step)")
            _ = try await store.undo()
            #expect(try box.text("Assets/A.ntex") == "pulled" && box.text("project.json") == pulled, "\(step)")
        }
    }

    /// Half a merge, or a missing file. Nothing is written over it, reading goes on, and saving works again once it is repaired.
    @Test func aBrokenManifestLeavesTheProjectUsable() async throws {
        let box = try Box(), store = try await ProjectStore.create(at: box.folder)
        let a = try await add(store, "one", "A")
        let good = try box.text("project.json"), broken = "<<<<<<< HEAD\n" + good
        for text in [broken, nil] {
            if let text { try box.write(text, "project.json") } else { try FileManager.default.removeItem(at: box.manifest) }
            #expect(await code { _ = try await store.replace(a.id, staged: staged(store, "two"), origin: nil, caller: .hand) } == "project.unreadable")
            #expect(await code { _ = try await store.undo() } == "project.unreadable")
            #expect(try text == nil ? !box.exists("project.json") : box.text("project.json") == text)
            #expect(await store.assets() == [a])
            #expect(await store.history().count == 1)
            #expect(try await store.asset("A") == a)
            #expect(try await store.state(of: a) == .current)
            #expect(try box.text("Assets/A.ntex") == "one")
            // An export doesn't need it.
            let part = try await staged(store, "part", "part.txt")
            #expect(try await store.publishExport(staged: part, profile: "p", name: text == nil ? "one.txt" : "two.txt").count == 1)
            try box.write(good, "project.json")
        }
        #expect(await code { _ = try await store.replace(a.id, staged: staged(store, "two"), origin: nil, caller: .hand) } == nil)
        #expect(try box.text("Assets/A.ntex") == "two")
    }

    /// A trained run writes its report into its source. That is a record, not a change that results depend on.
    @Test(arguments: [false, true]) func onlyThePartThatCountsMakesResultsOutOfDate(_ isFolder: Bool) async throws {
        // The settings come first, then "history" and anything. In a folder, only the file "settings" counts.
        let reads = Mutex(0)
        let kind = AssetKind(id: "motion", fileExtension: "motion", isFolder: isFolder, inspect: { _ in [:] }, content: { url in
            reads.withLock { $0 += 1 }
            let text = try String(contentsOf: isFolder ? url.appending(path: "settings") : url, encoding: .utf8)
            guard !text.hasPrefix("broken") else { throw CommandError("motion.unreadable", "Not a motion.") }
            return Data(text.components(separatedBy: "history")[0].utf8)
        })
        let box = try Box(), store = try await ProjectStore.create(at: box.folder, kinds: [kind])
        func file(_ settings: String, _ history: String, _ store: ProjectStore) async throws -> URL {
            isFolder ? try await stagedFolder(store, ["settings": settings, "models/one": "history " + history], "x.motion") : try await staged(store, settings + "history " + history, "x.motion")
        }
        func change(_ settings: String, _ history: String, _ store: ProjectStore) async throws {
            _ = try await store.replace(source.id, staged: file(settings, history, store), origin: nil, caller: .hand)
        }
        let source = try await store.add(staged: file("a", "", store), name: "Walk", kind: "motion", tool: "motion", origin: nil, caller: .hand)
        let part = try kind.contentHash(of: store.url(of: source))
        #expect(part == FileHash.sha256(Data("a".utf8)))
        func result(_ name: String, _ content: String?) async throws -> Asset {
            try await add(store, name, name, origin: Origin(command: "motion.train", settings: [:], sources: [AssetSource(asset: source.id, sha256: source.sha256, role: "motion", content: content)]))
        }
        let new = try await result("New", part), old = try await result("Old", nil)
        #expect(try await store.state(of: new) == .current)

        try await change("a", "one run", store)
        #expect(try await store.state(of: new) == .current)
        #expect(try await store.state(of: old) == .outOfDate, "a source without that hash keeps the old rule")
        // Read once for each version of the file, however often the list is drawn.
        let count = reads.withLock { $0 }
        for _ in 0..<5 { _ = try await store.state(of: new) }
        #expect(reads.withLock { $0 } == count)

        try await change("b", "one run", store)
        #expect(try await store.state(of: new) == .outOfDate)
        _ = try await store.undo()
        #expect(try await store.state(of: new) == .current)

        // Changed by another program: the same two answers, and the source itself still says that it was changed.
        let place = store.url(of: source), settings = isFolder ? place.appending(path: "settings") : place
        try Data("ahistory by hand".utf8).write(to: isFolder ? place.appending(path: "models/one") : settings)
        #expect(try await store.state(of: new) == .current)
        #expect(try await store.state(of: store.asset(source.id)) == .changedOutside)
        try Data("chistory".utf8).write(to: settings)
        #expect(try await store.state(of: new) == .outOfDate)
        try Data("broken".utf8).write(to: settings)
        #expect(try await store.state(of: new) == .outOfDate)
        try FileManager.default.removeItem(at: place)
        #expect(try await store.state(of: new) == .outOfDate)
        await store.close()

        // Opened by a program that doesn't know the kind, the old rule holds. The hash stays in project.json.
        #expect(try box.text("project.json").contains(#""content" : "\#(part!)""#))
        let plain = try await ProjectStore.open(at: box.folder)
        #expect(try await plain.state(of: new) == .outOfDate)
        await plain.close()
    }

    @Test func states() async throws {
        let box = try Box()
        let store = try await ProjectStore.create(at: box.folder)
        let material = try await store.add(staged: stagedFolder(store, ["material.json": "1"]), name: "Brick", kind: "material", tool: "material", origin: nil, caller: .hand)
        let source = AssetSource(asset: material.id, sha256: material.sha256, role: "material")
        let texture = try await add(store, "t", "Brick", origin: Origin(command: "texture.train", settings: [:], sources: [source]))
        #expect(await code { _ = try await store.asset("Brick") } == "asset.ambiguous")
        #expect(await code { _ = try await store.asset("None") } == "asset.notFound")
        #expect(try await store.state(of: texture) == .current)
        _ = try await store.replace(material.id, staged: stagedFolder(store, ["material.json": "2"]), origin: nil, caller: .hand)
        #expect(try await store.state(of: texture) == .outOfDate)
        _ = try await store.undo()
        #expect(try await store.state(of: texture) == .current)
        try box.write("3", "Assets/Brick.pbrmaterial/material.json")
        #expect(try await store.state(of: material) == .changedOutside)
        #expect(try await store.state(of: texture) == .outOfDate)
        try FileManager.default.removeItem(at: store.url(of: texture))
        #expect(try await store.state(of: texture) == .missing)
        try await store.remove(texture.id, caller: .hand)
        _ = try await store.undo()
        #expect(try await store.state(of: texture) == .missing)
    }

    @Test func unchangedFilesAreHashedOnce() async throws {
        let box = try Box()
        let store = try await ProjectStore.create(at: box.folder)
        let a = try await add(store, "one", "A")
        _ = try await store.rename(a.id, to: "B", caller: .hand)
        let read = await store.cache.filesRead
        for _ in 0..<5 { #expect(try await store.state(of: a) == .current) }
        #expect(await store.cache.filesRead == read)
        // Same size and same modification date must still be noticed.
        let file = box.at("Assets/B.ntex"), date = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate]!
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data("two".utf8)); try handle.close()
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        #expect(try await store.state(of: a) == .changedOutside)
    }

    @Test func badNames() async throws {
        let box = try Box()
        let store = try await ProjectStore.create(at: box.folder)
        let long = String(repeating: "é", count: 126)
        for name in ["", " ", "a/b", "a\\b", "a:b", ".a", ".\u{301}a", "..", "a\0b", "a\n", " a", long, "a/\u{301}b"] {
            #expect(await code { _ = try await add(store, "x", name) } == "usage.badName", "\(name.debugDescription)")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.at("Assets").path).isEmpty)
        let a = try await add(store, "x", "Café")
        for name in ["CAFÉ", "cafe\u{301}", "café.NTEX"] {
            #expect(await code { _ = try await add(store, "y", name) } == "asset.exists", "\(name)")
        }
        try box.write("mine", "Assets/Loose.ntex")
        #expect(await code { _ = try await store.rename(a.id, to: "loose", caller: .hand) } == "asset.exists")
        let b = try await store.rename(a.id, to: "CAFÉ", caller: .hand)
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.at("Assets").path).contains { $0 == "CAFÉ.ntex" })
        #expect(try await store.state(of: b) == .current)
        _ = try await store.undo()
        #expect(try await store.state(of: a) == .current)
        #expect(try await add(store, "z", "Same.ntex").path == "Assets/Same.ntex")
    }

    @Test(arguments: ["../x", "Assets/../../x", "/etc/hosts", "Assets//x", "Assets/./x", ".gametools/lock", "Assets", "project.json", "Assets/x\\u0000"])
    func escapingPathsAreRefused(_ path: String) async throws {
        let box = try Box()
        try box.writeManifest(path: path)
        #expect(await code { _ = try await ProjectStore.open(at: box.folder) } == "project.unsafePath")
    }

    @Test func linksAreRefused() async throws {
        let box = try Box(), outside = try Box()
        try outside.write("secret", "secret")
        try FileManager.default.createDirectory(at: box.at("Assets"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: box.at("Assets/s"), withDestinationURL: outside.at("secret"))
        try box.writeManifest(path: "Assets/s")
        #expect(await code { _ = try await ProjectStore.open(at: box.folder) } == "project.unsafePath")

        let store = try await { try FileManager.default.removeItem(at: box.manifest); return try await ProjectStore.create(at: box.folder) }()
        let a = try await add(store, "x", "A")
        try FileManager.default.removeItem(at: box.at("Assets/A.ntex"))
        try FileManager.default.createSymbolicLink(at: box.at("Assets/A.ntex"), withDestinationURL: outside.at("secret"))
        #expect(store.url(of: a).lastPathComponent == "unsafe-path")
        #expect(await code { _ = try await store.state(of: a) } == "project.unsafePath")
        #expect(await code { try await store.remove(a.id, caller: .hand) } == "project.unsafePath")

        let folder = try await stagedFolder(store, ["a": "1"])
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "l"), withDestinationURL: outside.at("secret"))
        #expect(await code { _ = try await store.add(staged: folder, name: "F", kind: "k", tool: "t", origin: nil, caller: .hand) } == "file.unsupported")
        #expect(await code { _ = try await store.add(staged: outside.at("secret"), name: "F", kind: "k", tool: "t", origin: nil, caller: .hand) } == "asset.notStaged")
        #expect(outside.exists("secret"))

        let trap = try Box()
        try trap.writeManifest(path: "Assets/x")
        try FileManager.default.createSymbolicLink(at: trap.at(".gametools"), withDestinationURL: outside.folder)
        #expect(await code { _ = try await ProjectStore.open(at: trap.folder) } == "project.unsafePath")
        #expect(!outside.exists("lock"))
    }

    @Test(arguments: [".gametools/jobs", ".gametools/staging", ".gametools/removed", "Assets"]) func workFoldersAreNotLinks(_ path: String) async throws {
        let box = try Box(), outside = try Box()
        await (try ProjectStore.create(at: box.folder)).close()
        try? FileManager.default.removeItem(at: box.at(path))
        try FileManager.default.createSymbolicLink(at: box.at(path), withDestinationURL: outside.folder)
        #expect(await code { _ = try await ProjectStore.open(at: box.folder) } == "project.unsafePath")
    }

    @Test func linkedAssetsStayWhereTheyAre() async throws {
        let box = try Box(), outside = try Box()
        try outside.write("far", "far.txt")
        let path = try ProjectStore.realPath(outside.at("far.txt"))
        try box.writeManifest(path: path, linked: true, sha: try FileHash.sha256(of: outside.at("far.txt")))
        let environment = ["GAMETOOLS_STATE_DIR": outside.at("state").path]
        try LinkApprovals(environment).allow(ProjectStore.realPath(outside.at("far.txt")), in: ProjectStore.realPath(box.folder))
        let store = try await ProjectStore.open(at: box.folder, environment: environment)
        let a = try await store.asset("A")
        #expect(try await store.state(of: a) == .current)
        #expect(await code { _ = try await store.replace(a.id, staged: staged(store, "x"), origin: nil, caller: .hand) } == "asset.linked")
        try await store.remove(a.id, caller: .hand)
        #expect(outside.exists("far.txt"))
        _ = try await store.undo()
        #expect(try box.text("project.json").contains(#""linked" : true"#))
    }

    @Test func unreadableProjects() async throws {
        let box = try Box()
        try box.writeManifest(path: "Assets/x", version: 2)
        #expect(await code { _ = try await ProjectStore.open(at: box.folder) } == "project.newerVersion")
        try box.write("{", "project.json")
        #expect(await code { _ = try await ProjectStore.open(at: box.folder) } == "project.unreadable")
        // A journal is untrusted too.
        try box.writeManifest(path: "Assets/x")
        let good = try box.text("project.json")
        let journal = Journal(moves: [Move(from: "Assets/x", to: "../stolen")], manifest: good, log: "{}", previousManifest: "")
        try JSONEncoder().encode(journal).write(to: box.at(".gametools/journal.json"))
        #expect(await code { _ = try await ProjectStore.open(at: box.folder) } == "project.unsafePath")
    }

    @Test func leftoversDoNotBreakOpening() async throws {
        let box = try Box()
        var store = try await ProjectStore.create(at: box.folder)
        _ = try await add(store, "one", "A")
        _ = try await staged(store, "orphan")
        await store.close()
        try box.write("half", ".gametools/journal.json.new")
        try box.write("not json", ".gametools/log.json")
        store = try await ProjectStore.open(at: box.folder)
        #expect(await store.assets().count == 1)
        #expect(await store.history().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.at(".gametools/staging").path).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.at(".gametools/removed").path).contains { $0.hasPrefix("log-") })
        await store.close()
        // A fresh clone has no .gametools and maybe no Assets.
        try FileManager.default.removeItem(at: box.at(".gametools"))
        try FileManager.default.removeItem(at: box.at("Assets"))
        store = try await ProjectStore.open(at: box.folder)
        #expect(try await store.state(of: store.assets()[0]) == .missing)
    }

    /// Another program puts a file in the way after the checks, right before the move.
    @Test func aFailedMoveTakesTheStepBack() async throws {
        let box = try Box()
        await (try ProjectStore.create(at: box.folder)).close()
        let foreign = box.at("Assets/B.ntex")
        let store = try await ProjectStore.open(at: box.folder, checkpoint: { if $0 == "journal" { try? Data("foreign".utf8).write(to: foreign) } })
        let before = try Data(contentsOf: box.manifest)
        #expect(await code { _ = try await add(store, "mine", "B") } == "asset.exists")
        #expect(try box.text("Assets/B.ntex") == "foreign")
        #expect(try Data(contentsOf: box.manifest) == before)
        #expect(!box.exists(".gametools/journal.json"))
        #expect(await store.history().isEmpty)
    }

    /// Once the files have moved, a failed last write must not undo or lose the step.
    /// A rename is refused because another program just took the new name. It must not happen later either.
    @Test(arguments: ["deleted at once", "stays for a while"]) func aRefusedRenameStaysRefused(_ journal: String) async throws {
        let box = try Box()
        await (try ProjectStore.create(at: box.folder)).close()
        let arm = Mutex(false)
        let store = try await ProjectStore.open(at: box.folder, checkpoint: { point in
            guard arm.withLock({ $0 }), point == "journal" else { return }
            try? box.write("theirs", "Assets/B.ntex")
            // Then the journal can't be deleted when the step is taken back.
            if journal != "deleted at once" { chmod(box.at(".gametools").path, 0o555) }
        })
        let a = try await add(store, "one", "A")
        arm.withLock { $0 = true }
        #expect(await code { _ = try await store.rename(a.id, to: "B", caller: .hand) } == "asset.exists")
        arm.withLock { $0 = false }
        chmod(box.at(".gametools").path, 0o755)
        #expect(box.exists(".gametools/journal.json") == (journal != "deleted at once"))
        try FileManager.default.removeItem(at: box.at("Assets/B.ntex"))
        _ = try await add(store, "two", "C")
        #expect(await store.history().map(\.name) == ["Add A", "Add C"] && !box.exists(".gametools/journal.json"))
        #expect(try box.text("Assets/A.ntex") == "one" && !box.exists("Assets/B.ntex"))
        await store.close()
    }

    /// The process died during a rename, an undo of a remove or an add, and there is a file at both places.
    @Test(arguments: ["rename", "undo remove", "add"], [false, true]) func afterACrashTheContentSaysWhatHappened(_ operation: String, _ moved: Bool) async throws {
        let box = try Box(), journal = box.at(".gametools/journal.json")
        await (try ProjectStore.create(at: box.folder)).close()
        let copy = Mutex<Data?>(nil), arm = Mutex(false)
        let store = try await ProjectStore.open(at: box.folder, checkpoint: { point in
            if point == "journal", arm.withLock({ $0 }) { copy.withLock { $0 = try? Data(contentsOf: journal) } }
        })
        let a = try await add(store, "one", "A")
        if operation == "undo remove" { try await store.remove(a.id, caller: .hand) }
        let manifest = try box.text("project.json"), log = try box.text(".gametools/log.json"), before = await store.history()
        arm.withLock { $0 = true }
        switch operation {
        case "rename": _ = try await store.rename(a.id, to: "B", caller: .hand)
        case "undo remove": _ = try await store.undo()
        default: _ = try await add(store, "two", "B")
        }
        let after = await store.history()
        await store.close()
        // Back to the moment in which the journal was written.
        let data = try #require(copy.withLock { $0 }), move = try JSONDecoder().decode(Journal.self, from: data).moves[0]
        try data.write(to: journal)
        try box.write(manifest, "project.json"); try box.write(log, ".gametools/log.json")
        if moved {
            guard operation != "add" else { return }       // nothing of others gets into staging
            try box.write("theirs", move.from)             // newer, at the old place
        } else {
            try FileManager.default.createDirectory(at: box.at(move.from).deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: box.at(move.to), to: box.at(move.from))
            try box.write("theirs", move.to)               // the new place was taken first
        }

        let again = try await ProjectStore.open(at: box.folder)
        #expect(await again.history() == (moved ? after : before))
        #expect(!box.exists(".gametools/journal.json"))
        #expect(try box.text(moved ? move.from : move.to) == "theirs")
        let ours = operation == "add" ? "two" : "one"
        if operation == "add" {
            let kept = try FileManager.default.contentsOfDirectory(atPath: box.at(".gametools/removed").path).map { try box.text(".gametools/removed/" + $0) }
            #expect(kept == [ours])
        } else { #expect(try box.text(moved ? move.to : move.from) == ours) }
        // Nothing in the project points at the other program's file.
        for asset in await again.assets() { #expect(try await again.state(of: asset) == .current, "\(asset.path)") }
        if operation == "undo remove", !moved {
            try FileManager.default.removeItem(at: box.at(move.to))
            #expect(try await again.undo() == "Remove A" && box.text("Assets/A.ntex") == "one")
        }
        await again.close()
    }

    @Test func aFailedLastWriteIsFinishedLater() async throws {
        let box = try Box()
        await (try ProjectStore.create(at: box.folder)).close()
        let block = box.at(".gametools/project.json.new")
        let store = try await ProjectStore.open(at: box.folder, checkpoint: { if $0 == "move 1" { try? FileManager.default.createDirectory(at: block, withIntermediateDirectories: false) } })
        let a = try await add(store, "one", "A")
        #expect(box.exists(".gametools/journal.json"))
        #expect(try await store.state(of: a) == .current)
        #expect(await code { _ = try await store.rename(a.id, to: "B", caller: .hand) } != nil)
        try FileManager.default.removeItem(at: block)
        #expect(try await store.undo() == "Add A")
        #expect(await store.assets().isEmpty)
    }

    @Test func exportsNeverReplace() async throws {
        let box = try Box()
        let store = try await ProjectStore.create(at: box.folder)
        let out = try await store.publishExport(staged: stagedFolder(store, ["b/c.png": "22", "a.png": "1"], "Brick"), profile: "unity", name: "Brick")
        #expect(out.map(\.path) == ["Exports/unity/Brick/a.png", "Exports/unity/Brick/b/c.png"])
        #expect(out.map(\.size) == [1, 2])
        #expect(await code { _ = try await store.publishExport(staged: staged(store, "x"), profile: "unity", name: "brick") } == "export.exists")
        #expect(await code { _ = try await store.publishExport(staged: staged(store, "x"), profile: "..", name: "x") } == "usage.badName")
        #expect(try await store.undo() == nil)
        let one = try await store.publishExport(staged: staged(store, "x"), profile: "unity", name: "x.png")
        #expect(one == [OutputFile(path: "Exports/unity/x.png", size: 1, sha256: try FileHash.sha256(of: box.at("Exports/unity/x.png")))])
    }
}

@Suite struct ProjectLockTests {
    /// Starting programs copies open files for an instant. That must not keep a closed project locked.
    @Test func closingUnlocksWhileProgramsStart() async throws {
        let box = try Box()
        let store = try await ProjectStore.create(at: box.folder)
        let path = await store.rootPath + "/lock"
        let busy = try await offThread {
            let done = DispatchSemaphore(value: 0), group = DispatchGroup()
            for _ in 0..<3 {
                group.enter()
                Thread.detachNewThread {
                    while done.wait(timeout: .now()) == .timedOut {
                        var pid = pid_t()
                        var arguments: [UnsafeMutablePointer<CChar>?] = [strdup("/usr/bin/true"), nil]
                        if posix_spawn(&pid, "/usr/bin/true", nil, nil, &arguments, nil) == 0 { waitpid(pid, nil, 0) }
                        free(arguments[0])
                    }
                    group.leave()
                }
            }
            var busy: [String: Int] = [:]
            for _ in 0..<20_000 { do { _ = try FolderLock(path) } catch { busy["\(error)", default: 0] += 1 } }
            for _ in 0..<3 { done.signal() }
            group.wait()
            return busy
        }
        #expect(busy.isEmpty)
    }
}

@Suite struct ProjectExportSetTests {
    /// A folder and its origin file, staged side by side.
    private func set(_ store: ProjectStore, _ name: String = "Brick") async throws -> [(staged: URL, name: String)] {
        let folder = try await stagedFolder(store, ["a.png": "1", "b/c.png": "22"], name)
        let note = folder.deletingLastPathComponent().appending(path: name + ".origin.json")
        try Data("note".utf8).write(to: note)
        return [(folder, name), (note, name + ".origin.json")]
    }
    private func exported(_ box: Box) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: box.at("Exports/p").path)) ?? []).sorted() }

    @Test func aSetArrivesTogether() async throws {
        let box = try Box()
        let store = try await ProjectStore.create(at: box.folder)
        let before = try Data(contentsOf: box.manifest)
        let out = try await store.publishExport(set(store), profile: "p")
        #expect(out.map(\.path) == ["Exports/p/Brick/a.png", "Exports/p/Brick/b/c.png", "Exports/p/Brick.origin.json"] && out.map(\.size) == [1, 2, 4])
        for file in out { #expect(try FileHash.sha256(of: box.at(file.path)) == file.sha256) }
        #expect(try Data(contentsOf: box.manifest) == before)
        #expect(await store.history().isEmpty)
        #expect(!box.exists(".gametools/journal.json"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.at(".gametools/staging").path).isEmpty)
        #expect(try await store.publishExport([], profile: "p").isEmpty)
    }

    @Test func everyNameIsCheckedFirst() async throws {
        let box = try Box()
        let store = try await ProjectStore.create(at: box.folder)
        try FileManager.default.createDirectory(at: box.at("Exports/p"), withIntermediateDirectories: true)
        try box.write("theirs", "Exports/p/brick.ORIGIN.json")
        let items = try await set(store)
        #expect(await code { _ = try await store.publishExport(items, profile: "p") } == "export.exists")
        #expect(await code { _ = try await store.publishExport([items[0], (items[1].staged, "../x")], profile: "q") } == "usage.badName")
        #expect(await code { _ = try await store.publishExport([items[0], (items[1].staged, "BRICK")], profile: "q") } == "export.sameName")
        #expect(await code { _ = try await store.publishExport([items[0], (items[0].staged, "Other")], profile: "q") } == "export.sameName")
        #expect(await code { _ = try await store.publishExport([items[0], (items[0].staged.appending(path: "a.png"), "Other")], profile: "q") } == "export.sameName")
        #expect(await code { _ = try await store.publishExport([items[0], (box.manifest, "Other")], profile: "q") } == "asset.notStaged")
        #expect(exported(box) == ["brick.ORIGIN.json"] && !box.exists("Exports/q"))
        #expect(FileManager.default.fileExists(atPath: items[0].staged.path))
        #expect(try await store.publishExport(items, profile: "q").count == 3)
    }

    /// The disk gives é back in two parts. Answers use the one spelling the project stores.
    @Test func pathsHaveOneSpelling() async throws {
        let box = try Box()
        let store = try await ProjectStore.create(at: box.folder)
        let name = "Co\u{302}te\u{301}"
        let folder = try await stagedFolder(store, ["\(name)/\(name).png": "1"], "part")
        let outputs = try await store.publishExport([(folder, name)], profile: name)
        let path = "Exports/Côté/Côté/Côté/Côté.png".precomposedStringWithCanonicalMapping
        #expect(outputs.map { Array($0.path.utf8) } == [Array(path.utf8)])
        #expect(try box.text(path) == "1")
    }

    /// Another program takes the second name after the checks. The first part goes back, and theirs stays.
    @Test func aFailedMoveTakesTheSetBack() async throws {
        let box = try Box()
        await (try ProjectStore.create(at: box.folder)).close()
        let foreign = box.at("Exports/p/Brick.origin.json")
        let store = try await ProjectStore.open(at: box.folder, checkpoint: { if $0 == "move 1" { try? Data("theirs".utf8).write(to: foreign) } })
        let items = try await set(store)
        #expect(await code { _ = try await store.publishExport(items, profile: "p") } == "export.exists")
        #expect(exported(box) == ["Brick.origin.json"] && !box.exists(".gametools/journal.json"))
        #expect(try box.text("Exports/p/Brick.origin.json") == "theirs")
        #expect(FileManager.default.fileExists(atPath: items[0].staged.appending(path: "a.png").path))
        _ = try await add(store, "one", "A")
    }

    /// A journal from an interrupted export, and what each state on disk becomes.
    @Test(arguments: ["waiting", "half", "landed", "blocked", "lost", "replaced", "edited project"]) func recovery(_ state: String) async throws {
        let box = try Box()
        let store = try await ProjectStore.create(at: box.folder)
        let items = try await set(store)
        let staging = ".gametools/staging/" + items[0].staged.deletingLastPathComponent().lastPathComponent + "/"
        let moves = items.map { Move(from: staging + $0.name, to: "Exports/p/" + $0.name) }
        let journal = Journal(moves: moves, exported: try items.map { try FileHash.sha256(of: $0.staged) })
        try JSONEncoder().encode(journal).write(to: box.at(".gametools/journal.json"))
        await store.close()
        let files = FileManager.default
        if state != "waiting" {
            try files.createDirectory(at: box.at("Exports/p"), withIntermediateDirectories: true)
            try files.moveItem(at: items[0].staged, to: box.at("Exports/p/Brick"))
        }
        switch state {
        case "landed": try files.moveItem(at: items[1].staged, to: box.at("Exports/p/Brick.origin.json"))
        case "blocked": try box.write("theirs", "Exports/p/Brick.origin.json")
        case "lost": try files.removeItem(at: items[1].staged)
        // Someone else's file is in the second place and ours is gone. It must not pass for ours.
        case "replaced": try files.removeItem(at: items[1].staged); try box.write("theirs", "Exports/p/Brick.origin.json")
        case "edited project": try box.write(box.text("project.json") + "\n", "project.json")
        default: break
        }
        let manifest = try box.text("project.json")
        let again = try await ProjectStore.open(at: box.folder)
        let whole = ["waiting", "half", "landed", "edited project"].contains(state), theirs = ["blocked", "replaced"].contains(state)
        #expect(exported(box) == (whole ? ["Brick", "Brick.origin.json"] : theirs ? ["Brick.origin.json"] : []))
        if theirs { #expect(try box.text("Exports/p/Brick.origin.json") == "theirs") }
        let kept = try files.contentsOfDirectory(atPath: box.at(".gametools/removed").path)
        #expect(kept.count == (whole ? 0 : 1) && kept.allSatisfy { box.exists(".gametools/removed/\($0)/b/c.png") })
        #expect(try box.text("project.json") == manifest)
        #expect(!box.exists(".gametools/journal.json"))
        _ = try await add(again, "one", "A")
    }

    @Test func aBadExportJournalIsRefused() async throws {
        let box = try Box()
        await (try ProjectStore.create(at: box.folder)).close()
        let good = ".gametools/staging/x/a"
        for (journal, expected) in [
            (Journal(moves: [Move(from: good, to: "Assets/a")], exported: ["0"]), "project.unsafePath"),
            (Journal(moves: [Move(from: good, to: "Exports/../a")], exported: ["0"]), "project.unsafePath"),
            (Journal(moves: [Move(from: "Assets/a", to: "Exports/p/a")], exported: ["0"]), "project.unsafePath"),
            (Journal(moves: [Move(from: good, to: "Exports/p/a")], exported: []), "project.journalUnreadable"),
            (Journal(moves: []), "project.journalUnreadable"),
        ] {
            try JSONEncoder().encode(journal).write(to: box.at(".gametools/journal.json"))
            #expect(await code { _ = try await ProjectStore.open(at: box.folder) } == expected)
        }
    }
}

@Suite struct ProjectFileHashTests {
    @Test func files() throws {
        let box = try Box()
        try box.write("abc", "f")
        #expect(try FileHash.sha256(of: box.at("f")) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        try Data(repeating: 7, count: 3_000_001).write(to: box.at("big"))
        #expect(try FileHash.sha256(of: box.at("big")) == FileHash.sha256(Data(repeating: 7, count: 3_000_001)))
        #expect(throws: CommandError.self) { try FileHash.sha256(of: box.at("none")) }
    }

    @Test func folders() throws {
        let one = try Box(), two = try Box()
        for (box, order) in [(one, ["a", "b", "c/d"]), (two, ["c/d", "b", "a"])] {
            try FileManager.default.createDirectory(at: box.at("c"), withIntermediateDirectories: true)
            for name in order { try box.write(name, name) }
        }
        let hash = try FileHash.sha256(of: one.folder)
        #expect(try FileHash.sha256(of: two.folder) == hash)
        try two.write("noise", ".DS_Store"); try two.write("noise", "c/.DS_Store")
        #expect(try FileHash.sha256(of: two.folder) == hash)
        try FileManager.default.createSymbolicLink(at: two.at("l"), withDestinationURL: one.at("a"))
        let linked = try FileHash.sha256(of: two.folder)
        #expect(linked != hash)
        try one.write("other", "a")
        #expect(try FileHash.sha256(of: two.folder) == linked)   // what the link points to is never read
        #expect(try FileHash.sha256(of: one.folder) != hash)
        #expect(throws: CommandError.self) { try FileHash.sha256(of: two.at("l")) }
    }
}
