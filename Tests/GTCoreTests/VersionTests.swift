import Foundation
import Testing
@testable import GTCore

/// Named states of an asset: what is kept, what comes back, and that nothing gets lost on the way.
@Suite struct VersionTests {
    private final class Desk: Sendable {
        let folder: URL, store: ProjectStore
        init() async throws {
            let given = FileManager.default.temporaryDirectory.appending(path: "gt-versions-\(UUID().uuidString)", directoryHint: .isDirectory)
            store = try await ProjectStore.create(at: given)
            folder = store.root
        }
        deinit { try? FileManager.default.removeItem(at: folder) }
        func at(_ path: String) -> URL { folder.appending(path: path) }
        var list: URL { at(".gametools/versions.json") }
        func names(_ path: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: at(path).path)) ?? []).sorted() }
        var kept: [String] { names(".gametools/versions") }
        func staged(_ text: String, folder isFolder: Bool = false) async throws -> URL {
            let url = try await store.stagingFolder().appending(path: isFolder ? "x.box" : "x.note")
            if isFolder {
                try FileManager.default.createDirectory(at: url.appending(path: "deep"), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: url.appending(path: "deep/part"))
            } else { try Data(text.utf8).write(to: url) }
            return url
        }
        func add(_ name: String, _ text: String, origin: Origin? = nil) async throws -> Asset {
            try await store.add(staged: staged(text), name: name, kind: "note", tool: "fake", origin: origin, caller: .hand)
        }
        func change(_ asset: Asset, _ text: String) async throws { _ = try await store.replace(asset.id, staged: staged(text), origin: nil, caller: .hand) }
        @discardableResult func keep(_ asset: Asset, _ name: String, _ caller: Caller = .hand) async throws -> AssetVersion {
            try await store.keepVersion(of: asset.id, name: name, caller: caller, dryRun: false)
        }
        @discardableResult func restore(_ asset: Asset, _ name: String) async throws -> Asset {
            try await store.restoreVersion(name, of: asset.id, caller: .hand, dryRun: false).asset
        }
        func text(_ asset: Asset) throws -> String { try String(contentsOf: at(asset.path), encoding: .utf8) }
    }
    private func code(_ body: () async throws -> Void) async -> String? {
        do { try await body(); return nil } catch { return (error as? CommandError)?.code ?? "\(error)" }
    }

    @Test func goingBackIsOneStep() async throws {
        let desk = try await Desk(), store = desk.store, made = Origin(command: "fake.make", settings: ["gain": 2])
        let asset = try await desk.add("Brick", "first", origin: made)
        let project = try Data(contentsOf: desk.at("project.json"))
        let version = try await desk.keep(asset, "  before the client call / v1: ")
        #expect(version.name == "before the client call / v1:" && version.sha256 == asset.sha256 && version.origin == made)
        // Nothing in the project changed.
        #expect(await store.history().count == 1)
        #expect(try Data(contentsOf: desk.at("project.json")) == project)

        try await desk.change(asset, "second")
        _ = try await store.rename(asset.id, to: "Wall", caller: .hand)
        let steps = await store.history().count
        let back = try await desk.restore(asset, "Before The Client Call / v1:")
        #expect(try desk.text(back) == "first")
        #expect(back.name == "Wall" && back.origin == made && back.sha256 == asset.sha256)
        #expect(await store.history().count == steps + 1)
        #expect(await store.history().last?.name == "Restore Wall")

        // The state it replaced had no name and is not lost.
        _ = try await store.undo()
        let undone = try await store.asset(asset.id)
        #expect(try desk.text(undone) == "second" && undone.origin == nil)
        _ = try await store.redo()
        #expect(try desk.text(back) == "first")

        // By id too, and a second time nothing happens.
        #expect(try await store.restoreVersion(version.id, of: asset.id, caller: .hand, dryRun: false).asset.sha256 == asset.sha256)
        #expect(await store.history().count == steps + 1)
        #expect(desk.names(".gametools/staging").isEmpty)
    }

    @Test func versionsAreListedNewestFirstAndSurviveOpening() async throws {
        let desk = try await Desk(), store = desk.store
        let asset = try await desk.add("One", "1"), other = try await desk.add("Two", "1")
        let first = try await desk.keep(asset, "a")
        let same = try await desk.keep(asset, "b", .agent)
        try await desk.keep(other, "a")
        // One content, one file.
        #expect(desk.kept == ["\(asset.sha256).note"])
        #expect(try await store.versions(of: asset.id) == [same, first])
        #expect(await code { try await desk.keep(asset, "A") } == "version.exists")
        await store.close()
        let again = try await ProjectStore.open(at: desk.folder)
        #expect(try await again.versions(of: asset.id) == [same, first])
        #expect(await code { _ = try await again.versions(of: asset.id); _ = try await store.versions(of: asset.id) } == "project.closed")
    }

    @Test func aFolderComesBackWhole() async throws {
        let desk = try await Desk(), store = desk.store
        let asset = try await store.add(staged: desk.staged("old", folder: true), name: "Case", kind: "box", tool: "fake", origin: nil, caller: .hand)
        try await desk.keep(asset, "old")
        _ = try await store.replace(asset.id, staged: desk.staged("new", folder: true), origin: nil, caller: .hand)
        try await desk.restore(asset, "old")
        #expect(try String(contentsOf: desk.at(asset.path + "/deep/part"), encoding: .utf8) == "old")
        #expect(try await store.state(of: store.asset(asset.id)) == .current)
    }

    @Test func badNames() async throws {
        let desk = try await Desk(), asset = try await desk.add("One", "1")
        for name in ["", "  \n", "a\nb", "a\u{0}b", "a\u{2028}b", String(repeating: "x", count: 101)] {
            #expect(await code { try await desk.keep(asset, name) } == "usage.badName", "\(name.debugDescription)")
        }
        #expect(desk.kept.isEmpty && !FileManager.default.fileExists(atPath: desk.list.path))
        try await desk.keep(asset, "打ち合わせ前 🎬")
        #expect(try await desk.store.versions(of: asset.id).map(\.name) == ["打ち合わせ前 🎬"])
        #expect(await code { try await desk.restore(asset, "nothing") } == "version.notFound")
        #expect(await code { _ = try await desk.store.keepVersion(of: "nobody", name: "a", caller: .hand, dryRun: false) } == "asset.notFound")
    }

    @Test func aChangeFromOutsideIsNeverOverwritten() async throws {
        let desk = try await Desk(), asset = try await desk.add("One", "1")
        try await desk.keep(asset, "a")
        try await desk.change(asset, "2")
        try Data("from outside".utf8).write(to: desk.at(asset.path))
        #expect(await code { try await desk.restore(asset, "a") } == "asset.changedOutside")
        #expect(await code { try await desk.keep(asset, "b") } == "asset.changedOutside")
        #expect(try desk.text(asset) == "from outside")
        // Accepted, it is a state like any other.
        _ = try await desk.store.acceptOutsideChange(asset.id, caller: .hand)
        try await desk.restore(asset, "a")
        _ = try await desk.store.undo()
        #expect(try desk.text(asset) == "from outside")

        try FileManager.default.removeItem(at: desk.at(asset.path))
        #expect(await code { try await desk.restore(asset, "a") } == "asset.missing")
        #expect(await code { try await desk.keep(asset, "c") } == "asset.missing")
    }

    @Test func aLinkedFileIsRefused() async throws {
        let b = try CommandBench(), file = try b.write("elsewhere/Far.note", "far")
        let store = try await ProjectStore.create(at: b.project, kinds: CommandFake.assetKinds)
        let asset = try await store.link(file, name: "Far", kind: "note", tool: "fake", origin: nil, caller: .hand)
        #expect(await code { _ = try await store.keepVersion(of: asset.id, name: "a", caller: .hand, dryRun: false) } == "asset.linked")
        #expect(await code { _ = try await store.restoreVersion("a", of: asset.id, caller: .hand, dryRun: false) } == "asset.linked")
        #expect(try String(contentsOf: file, encoding: .utf8) == "far")
        await store.close()
    }

    /// Emptying the removed items takes the earlier content of steps, and never that of a version.
    @Test func cleaningUpKeepsVersions() async throws {
        let desk = try await Desk(), store = desk.store, asset = try await desk.add("One", "1")
        try await desk.keep(asset, "a")
        try await desk.change(asset, "2")
        try await store.emptyRemoved(store.removedItems())
        #expect(await !store.hasRemovedItems())
        try await desk.restore(asset, "a")
        #expect(try desk.text(asset) == "1")

        // A removed asset has its versions again when it comes back.
        try await store.remove(asset.id, caller: .hand)
        _ = try await store.undo()
        #expect(try await store.versions(of: asset.id).count == 1)
    }

    @Test func forgettingKeepsWhatOthersNeed() async throws {
        let desk = try await Desk(), store = desk.store, asset = try await desk.add("One", "1")
        try await desk.keep(asset, "a"); try await desk.keep(asset, "b")
        // What a crash could leave.
        try Data("lost".utf8).write(to: desk.at(".gametools/versions/orphan.note"))
        _ = try await store.forgetVersion("a", of: asset.id, caller: .hand, dryRun: true)
        #expect(try await store.versions(of: asset.id).count == 2)
        _ = try await store.forgetVersion("a", of: asset.id, caller: .hand, dryRun: false)
        #expect(desk.kept == ["\(asset.sha256).note"])
        try await desk.change(asset, "2")
        try await desk.restore(asset, "b")
        _ = try await store.forgetVersion("b", of: asset.id, caller: .hand, dryRun: false)
        #expect(desk.kept.isEmpty && desk.names(".gametools/removed").count { $0.hasPrefix("version-") } == 2)
        #expect(try await store.versions(of: asset.id).isEmpty)
        #expect(try desk.text(asset) == "1")
        try await store.emptyRemoved(store.removedItems())
        #expect(await !store.hasRemovedItems())
    }

    @Test func damagedContentIsNotPutBack() async throws {
        let desk = try await Desk(), asset = try await desk.add("One", "1"), version = try await desk.keep(asset, "a")
        try await desk.change(asset, "2")
        try Data("9".utf8).write(to: desk.store.url(of: version))
        #expect(await code { try await desk.restore(asset, "a") } == "version.missing")
        #expect(try desk.text(asset) == "2")
        // The same content kept again repairs it, and the damaged file is put away.
        _ = try await desk.store.undo()
        try await desk.keep(asset, "b")
        #expect(desk.names(".gametools/removed").contains { $0.hasPrefix("version-") })
        _ = try await desk.store.redo()
        try await desk.restore(asset, "a")
        #expect(try desk.text(asset) == "1")
        try FileManager.default.removeItem(at: desk.store.url(of: version))
        try await desk.change(asset, "3")
        #expect(await code { try await desk.restore(asset, "a") } == "version.missing")
    }

    /// A project from before there were versions opens as it is, and what this version doesn't know stays in both files.
    @Test func olderAndNewerFiles() async throws {
        let desk = try await Desk(), asset = try await desk.add("One", "1")
        await desk.store.close()
        var project = try #require(String(data: Data(contentsOf: desk.at("project.json")), encoding: .utf8))
        project = project.replacing("\"format\"", with: "\"future\" : {\"a\" : 1},\n  \"format\"", maxReplacements: 1)
        try Data(project.utf8).write(to: desk.at("project.json"))
        var store = try await ProjectStore.open(at: desk.folder)
        #expect(try await store.versions(of: asset.id).isEmpty)
        _ = try await store.keepVersion(of: asset.id, name: "a", caller: .hand, dryRun: false)

        var list = try #require(String(data: Data(contentsOf: desk.list), encoding: .utf8))
        list = list.replacing("\"caller\"", with: "\"mood\" : \"good\", \"caller\"").replacing("\"format\"", with: "\"later\" : [1], \"format\"")
        try Data(list.utf8).write(to: desk.list)
        _ = try await store.keepVersion(of: asset.id, name: "b", caller: .hand, dryRun: false)
        let saved = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: desk.list))
        #expect(saved["later"] == [1] && saved["versions"]?.arrayValue?.map { $0["mood"]?.stringValue } == ["good", nil])
        _ = try await store.replace(asset.id, staged: { let url = try await store.stagingFolder().appending(path: "x.note"); try Data("2".utf8).write(to: url); return url }(), origin: nil, caller: .hand)
        _ = try await store.restoreVersion("a", of: asset.id, caller: .hand, dryRun: false)
        #expect(try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: desk.at("project.json")))["future"] == ["a": 1])

        // A list that can't be read is left alone.
        for (text, code) in [("{", "versions.unreadable"), (list.replacing("\"schemaVersion\" : 1", with: "\"schemaVersion\" : 2"), "versions.newerVersion"),
                             (list.replacing("\"file\" : \"", with: "\"file\" : \"../"), "versions.unreadable")] {
            #expect(text != list)
            try Data(text.utf8).write(to: desk.list)
            #expect(await self.code { _ = try await store.keepVersion(of: asset.id, name: "c", caller: .hand, dryRun: false) } == code)
            #expect(await self.code { _ = try await store.versions(of: asset.id) } == code)
            #expect(try Data(contentsOf: desk.list) == Data(text.utf8))
        }
        await store.close()
        // The project itself opens all the same.
        store = try await ProjectStore.open(at: desk.folder)
        #expect(try await store.asset(asset.id).name == "One")
    }

    /// A stop at any point leaves the list as it was or with the new version, and every version it names has its content.
    @Test func aStopWhileKeepingLosesNothing() async throws {
        for stop in ["version content", "version list"] {
            let desk = try await Desk(), asset = try await desk.add("One", "1")
            await desk.store.close()
            let copy = FileManager.default.temporaryDirectory.appending(path: "gt-versions-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: copy) }
            // What is on disk at that moment is what a crash would leave.
            let store = try await ProjectStore.open(at: desk.folder, checkpoint: { if $0 == stop { try? FileManager.default.copyItem(at: desk.folder, to: copy) } })
            _ = try await store.keepVersion(of: asset.id, name: "a", caller: .hand, dryRun: false)
            let after = try await ProjectStore.open(at: copy), found = try await after.versions(of: asset.id)
            #expect(found.count == (stop == "version list" ? 1 : 0))
            for version in found { #expect(try FileHash.sha256(of: after.url(of: version)) == version.sha256) }
            _ = try await after.keepVersion(of: asset.id, name: "b", caller: .hand, dryRun: false)
            #expect(try await after.versions(of: asset.id).first?.name == "b")
        }
    }

    // MARK: The commands

    private func run(_ b: CommandBench, _ name: String, _ input: JSONValue, _ caller: Caller = .agent, dryRun: Bool = false) async -> CommandAnswer {
        await b.host().execute(name, input: input, caller: caller, dryRun: dryRun)
    }

    @Test func theCommands() async throws {
        let b = try CommandBench()
        try #require(await b.cli("project", "init", b.project.path).code == 0)
        let one = try b.write("in/One.note", "hi")
        try #require(await run(b, "asset.import", ["file": .string(one.path)], .cli).ok)

        #expect(await run(b, "asset.versions", ["asset": "One"]).result["versions"] == [])
        #expect(await run(b, "asset.keep", ["asset": "One", "name": "start"], dryRun: true).ok)
        #expect(await run(b, "asset.versions", ["asset": "One"]).result["versions"] == [])
        // The command line, as a person types it.
        let kept = await b.cli("asset", "keep", "One", "before the client call", "--project", b.project.path)
        #expect(kept.code == 0, "\(kept.err)")
        #expect(await run(b, "asset.keep", ["asset": "One", "name": " "]).error?.code == "usage.badName")

        let store = try await ProjectStore.open(at: b.project), asset = try await store.asset("One")
        let staged = try await store.stagingFolder().appending(path: "x.note")
        try Data("bye".utf8).write(to: staged)
        _ = try await store.replace(asset.id, staged: staged, origin: nil, caller: .hand)
        await store.close()

        let listed = await run(b, "asset.versions", ["asset": "One", "pictures": true])
        let row = try #require(listed.result["versions"]?.arrayValue?.first)
        #expect(row["name"] == "before the client call" && row["by"] == "cli" && row["isCurrent"] == false)
        #expect(row["date"]?.stringValue.flatMap { try? Date($0, strategy: .iso8601) }.map { abs($0.timeIntervalSinceNow) < 600 } == true)
        #expect(row["picture"]?.stringValue.map { FileManager.default.fileExists(atPath: $0) } == true && listed.outputs.count == 1)

        let dry = await run(b, "asset.restore", ["asset": "One", "version": "before the client call"], dryRun: true)
        #expect(dry.ok && dry.result["changed"] == true)
        #expect(try String(contentsOf: b.project.appending(path: asset.path), encoding: .utf8) == "bye")
        let back = await run(b, "asset.restore", ["asset": "One", "version": "before the client call"])
        #expect(back.ok && back.result["changed"] == true && back.result["version"]?["isCurrent"] == true && back.result["state"] == "current")
        #expect(try String(contentsOf: b.project.appending(path: asset.path), encoding: .utf8) == "hi")
        #expect(await run(b, "asset.restore", ["asset": "One", "version": "before the client call"]).result["changed"] == false)
        // The agent's own step.
        #expect(await run(b, "project.undo", [:]).ok)
        #expect(try String(contentsOf: b.project.appending(path: asset.path), encoding: .utf8) == "bye")

        // Only a person lets a version go.
        #expect(await run(b, "asset.forgetVersion", ["asset": "One", "version": "before the client call"]).error?.code == "approval.required")
        #expect(await run(b, "asset.forgetVersion", ["asset": "One", "version": "before the client call"], .hand).ok)
        #expect(await run(b, "asset.versions", ["asset": "One"]).result["versions"] == [])
    }
}
