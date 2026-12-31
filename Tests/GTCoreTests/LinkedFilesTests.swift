import Darwin
import Foundation
import Testing
@testable import GTCore

/// Files outside the project. A project can come from anywhere, and what it says about them counts for nothing until a person agrees.
@Suite struct LinkedFilesTests {
    /// A project from elsewhere that names a file of this user.
    private static func hostile(_ text: String = "my secret") async throws -> (bench: CommandBench, file: URL) {
        let b = try CommandBench()
        #expect(await b.cli("project", "init", b.project.path).code == 0)
        _ = try b.write("Game/Profiles/all.json", #"{"name":"all","upAxis":"y","units":"m","normalY":"+y","formats":{"note":["txt","source"]},"layout":"{name}"}"#)
        let file = URL(filePath: try ProjectStore.realPath(b.write("private/Diary.note", text)))
        try name(file.path, in: b)
        return (b, file)
    }
    /// Writes the link into project.json, as Git or an editor would.
    private static func name(_ path: String, in b: CommandBench, id: String = "x1", kind: String = "note") throws {
        let url = b.project.appending(path: "project.json")
        var manifest = try Manifest(Data(contentsOf: url))
        let hash = (try? FileHash.sha256(of: URL(filePath: path))) ?? String(repeating: "0", count: 64)
        manifest.assets[id] = AssetRecord(Asset(id: id, name: "Diary", kind: kind, tool: "fake", path: path, sha256: hash, origin: nil), linked: true)
        try manifest.data().write(to: url)
    }
    private func run(_ b: CommandBench, _ name: String, _ input: JSONValue = [:], _ caller: Caller = .hand, dryRun: Bool = false, allowRead: [URL]? = nil) async -> CommandAnswer {
        await b.host(allowRead: allowRead).execute(name, input: input, caller: caller, dryRun: dryRun)
    }
    /// Everything in the project folder, as one text.
    private func everything(in b: CommandBench) throws -> String {
        try FileHash.files(in: b.project.path).filter { !$0.hasPrefix(".gametools/lock") }.map { $0 + "\n" + String(decoding: try Data(contentsOf: b.project.appending(path: $0)), as: UTF8.self) }.joined(separator: "\n")
    }
    private func text(_ answer: CommandAnswer) throws -> String { String(decoding: try JSONEncoder().encode(answer), as: UTF8.self) }

    // MARK: The project from elsewhere

    /// No command brings out a byte, whoever runs it.
    @Test(arguments: [Caller.agent, .cli, .hand]) func aProjectCannotNameAnyFile(_ caller: Caller) async throws {
        let (b, file) = try await Self.hostile(), only = caller == .agent ? [b.project] : nil
        for (name, input) in [("asset.accept", ["asset": "Diary"]), ("asset.preview", ["asset": "Diary"]), ("project.export", ["profile": "all"]),
                              ("project.export", ["profile": "all", "assets": ["Diary"], "name": "Two"])] as [(String, JSONValue)] {
            for dryRun in [true, false] {
                let answer = await run(b, name, input, caller, dryRun: dryRun, allowRead: only)
                #expect(answer.error?.code == "asset.notAllowed", "\(name): \(answer)")
                #expect(try !text(answer).contains("secret"))
            }
        }
        let shown = await run(b, "asset.inspect", ["asset": "Diary"], caller, allowRead: only)
        #expect(shown.ok && shown.result["facts"] == nil && shown.warnings.contains { $0.contains("asset.allow") })
        for row in [shown.result, await run(b, "asset.list", [:], caller, allowRead: only).result["assets"]?.arrayValue?.first] {
            #expect(row?["linked"] == true && row?["allowed"] == false && row?["state"] == "notAllowed" && row?["path"] == .string(file.path))
        }
        // One link that isn't allowed doesn't close the rest of the project.
        let info = await run(b, "project.info", [:], caller, allowRead: only)
        #expect(info.ok && info.result["assets"] == 1 && info.result["attention"]?.arrayValue?.first?["state"] == "notAllowed", "\(info)")
        #expect(try !everything(in: b).contains("secret"))
        #expect(try String(contentsOf: file, encoding: .utf8) == "my secret")
        // It can still be named and thrown out.
        #expect(await run(b, "asset.rename", ["asset": "Diary", "name": "Odd"], caller, allowRead: only).ok)
        #expect(await run(b, "asset.remove", ["asset": "Odd"]).ok && FileManager.default.fileExists(atPath: file.path))
    }

    /// Below the commands: no way from the asset to the file, and its content is not even hashed.
    @Test func theStoreGivesNoWayToTheFile() async throws {
        let (b, file) = try await Self.hostile()
        let good = try Data(contentsOf: b.project.appending(path: "project.json"))
        try Self.name("/etc/../etc/hosts", in: b, id: "x2")
        await #expect(throws: CommandError.self) { try await ProjectStore.open(at: b.project, kinds: commandFakes.assetKinds) }
        try good.write(to: b.project.appending(path: "project.json"))
        try Self.name("/etc/hosts", in: b, id: "x2")
        let store = try await ProjectStore.open(at: b.project, kinds: commandFakes.assetKinds)
        for id in ["x1", "x2"] {
            let asset = try await store.asset(id)
            #expect(asset.isLinked && !store.isAllowed(asset))
            #expect(!FileManager.default.fileExists(atPath: store.url(of: asset).path))
            for act in [{ _ = try await store.state(of: asset) }, { _ = try await store.acceptOutsideChange(id, caller: .hand) }] as [() async throws -> Void] {
                do { try await act(); Issue.record("read") } catch { #expect(CommandError(wrapping: error).code == "asset.notAllowed") }
            }
        }
        // Something made from it is as it was: nothing can be compared.
        let staged = try await store.stagingFolder().appending(path: "x.note")
        try Data("made".utf8).write(to: staged)
        let made = try await store.add(staged: staged, name: "Made", kind: "note", tool: "fake",
                                       origin: Origin(command: "c", settings: [:], sources: [AssetSource(asset: "x1", sha256: FileHash.sha256(of: file), role: "material")]), caller: .hand)
        #expect(try await store.state(of: made) == .current)
        try Data("other".utf8).write(to: file)
        #expect(try await store.state(of: made) == .current)
        await store.close()
    }

    /// The worker finds its sources through project.json by itself, also when that changed after the job was asked for.
    @Test func aJobCannotReadItEither() async throws {
        let bench = try await JobBench()
        try Data("my secret".utf8).write(to: bench.base.appending(path: "clay.txt"))
        let root = try ProjectStore.realPath(bench.root), file = try ProjectStore.realPath(bench.base.appending(path: "clay.txt")), hash = try FileHash.sha256(of: URL(filePath: file))
        var manifest = Manifest(projectID: "p")
        manifest.assets["m1"] = AssetRecord(Asset(id: "m1", name: "Clay", kind: "material", tool: "material", path: file, sha256: hash, origin: nil), linked: true)
        try manifest.data().write(to: bench.root.appending(path: "project.json"))
        let source = [AssetSource(asset: "m1", sha256: hash, role: "material")]
        let refused = try await bench.center.start(dummyRequest(sources: source)).id
        #expect(try await bench.wait(refused).error?.code == "asset.notAllowed")
        #expect(try FileManager.default.contentsOfDirectory(atPath: bench.folder(refused).output.path).isEmpty)
        // With a person's yes for this path it does.
        try LinkApprovals(bench.environment).allow(file, in: root)
        let good = try await bench.center.start(dummyRequest(sources: source)).id
        #expect(try await bench.wait(good).state == .done)
        #expect(try String(contentsOf: bench.folder(good).output.appending(path: "made.dummy"), encoding: .utf8) == "my secret used")
    }

    // MARK: Allowing it

    @Test func onlyAPersonAllowsIt() async throws {
        let (b, file) = try await Self.hostile(), other = try b.write("private/Other.note", "other")
        let input: JSONValue = ["asset": "Diary", "file": .string(file.path)]
        #expect(await run(b, "asset.allow", input, .agent).error?.code == "approval.personOnly")
        #expect(await b.cli("--project", b.project.path, "asset", "allow", "Diary", file.path).err.contains("needs a person's approval"))
        let declined = await b.cli("--project", b.project.path, "asset", "allow", "Diary", file.path, typed: "no")
        #expect(declined.code != 0 && declined.err.contains(file.path) && declined.err.contains("for agents too"), "\(declined.err)")
        // The person saw another path than the one the project has now.
        for dryRun in [true, false] {
            #expect(await run(b, "asset.allow", ["asset": "Diary", "file": .string(other.path)], dryRun: dryRun).error?.code == "asset.otherFile")
        }
        #expect(await run(b, "asset.allow", input, dryRun: true).result["allowed"] == false)
        #expect(await run(b, "asset.link", ["file": .string(file.path)]).error?.code == "asset.notAllowed")   // it is there already
        #expect(await run(b, "asset.list").result["assets"]?.arrayValue?.first?["allowed"] == false)

        #expect(await b.cli("--project", b.project.path, "asset", "allow", "Diary", file.path, typed: "Diary").code == 0)
        let shown = await run(b, "asset.inspect", ["asset": "Diary"], .agent).result
        #expect(shown["allowed"] == true && shown["state"] == "current" && shown["facts"]?["text"] == "my secret")
        // Allowing is about this Mac and no step of the project.
        #expect(await run(b, "project.undo").error?.code == "project.nothingToUndo")

        // The yes was for this path in this project, and for nothing else.
        let copy = b.base.appending(path: "Copy")
        try FileManager.default.copyItem(at: b.project, to: copy)
        let store = try await ProjectStore.open(at: copy, kinds: commandFakes.assetKinds)
        let copied = try await store.asset("Diary")
        #expect(!store.isAllowed(copied))
        await store.close()
        try Self.name(ProjectStore.realPath(other), in: b)
        #expect(await run(b, "asset.inspect", ["asset": "Diary"]).result["allowed"] == false)
    }

    /// What was allowed was this file, not wherever the path leads later.
    @Test func aLinkInItsPlaceIsNotAllowed() async throws {
        let (b, file) = try await Self.hostile("plain"), secret = try b.write("deep/Diary.note", "my secret")
        #expect(await run(b, "asset.allow", ["asset": "Diary", "file": .string(file.path)]).ok)
        #expect(await run(b, "asset.accept", ["asset": "Diary"], .agent).ok)
        for whole in [false, true] {
            let place = whole ? file.deletingLastPathComponent() : file
            try FileManager.default.removeItem(at: place)
            try FileManager.default.createSymbolicLink(at: place, withDestinationURL: whole ? secret.deletingLastPathComponent() : secret)
            #expect(await run(b, "asset.accept", ["asset": "Diary"], .agent).error?.code == "asset.notAllowed", "\(whole)")
            #expect(await run(b, "asset.allow", ["asset": "Diary", "file": .string(place.path)]).error != nil)
            try FileManager.default.removeItem(at: place)
            if !whole { try Data("plain".utf8).write(to: file) }
        }
        #expect(try !everything(in: b).contains("secret"))
    }

    // MARK: Linking

    @Test func linkingIsAStepAndMakesNoCopy() async throws {
        let b = try CommandBench()
        #expect(await b.cli("project", "init", b.project.path).code == 0)
        let file = URL(filePath: try ProjectStore.realPath(b.write("Art/Rock.note", "hi"))), input: JSONValue = ["file": .string(file.path)]
        for caller in [Caller.agent, .cli] {
            #expect(await run(b, "asset.link", input, caller).error?.code == "approval.required")
            #expect(await run(b, "asset.link", input, caller, dryRun: true).warnings.contains { $0.contains("needs a person's approval") })
        }
        #expect(await run(b, "asset.link", input, .agent, dryRun: true, allowRead: [b.project]).error?.code == "path.notAllowed")
        #expect(await run(b, "asset.list").result["assets"] == [])

        let made = await run(b, "asset.link", input)
        #expect(made.ok && made.result["linked"] == true && made.result["allowed"] == true && made.result["state"] == "current" && made.result["kind"] == "note", "\(made)")
        #expect(try made.result["sha256"] == .string(FileHash.sha256(of: file)) && made.result["path"] == .string(file.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.project.appending(path: "Assets").path).isEmpty)
        #expect(await run(b, "asset.link", input).error?.code == "asset.exists")
        // The path stands once in project.json, where it is needed, and not in the origin.
        #expect(await run(b, "asset.inspect", ["asset": "Rock"]).result["origin"]?["settings"] == ["file": "Rock.note"])

        // Its own program may change it. That is told, and accepted like any outside change.
        try Data("changed".utf8).write(to: file)
        #expect(await run(b, "asset.inspect", ["asset": "Rock"]).result["state"] == "changedOutside")
        #expect(await run(b, "asset.accept", ["asset": "Rock"], .agent).result["state"] == "current")

        #expect(await run(b, "project.undo", [:], .agent).ok)
        #expect(await run(b, "project.undo", [:], .agent).error?.code == "approval.required")
        #expect(await run(b, "project.undo").result["step"] == "Link Rock")
        #expect(await run(b, "asset.list").result["assets"] == [])
        #expect(await run(b, "project.redo").ok)
        #expect(await run(b, "asset.inspect", ["asset": "Rock"]).result["allowed"] == true)
        #expect(await run(b, "asset.remove", ["asset": "Rock"]).ok)
        #expect(try String(contentsOf: file, encoding: .utf8) == "changed")
    }

    @Test func onlyTheToolsOwnFilesOutsideTheSystem() async throws {
        let b = try CommandBench()
        #expect(await b.cli("project", "init", b.project.path).code == 0)
        func code(_ path: String, kind: String? = nil) async -> String? {
            await run(b, "asset.link", kind.map { ["file": .string(path), "as": .string($0)] } ?? ["file": .string(path)]).error?.code
        }
        #expect(await code("/etc/hosts") == "asset.unknownKind")
        #expect(await code("/etc/hosts", kind: "note") == "asset.wrongKind")
        #expect(await code(try b.write("Art/Broken.note", "broken").path) == "fake.broken")
        #expect(await code(try b.write("Game/Inside.note", "in").path) == "asset.insideProject")
        #expect(await code(b.base.appending(path: "Art/Missing.note").path) != nil)
        // A folder's name decides nothing by itself.
        for (path, kind) in [("Art/A.note/x", nil), ("Art/B.box", "box")] as [(String, String?)] {
            let file = try b.write(path, "x")
            #expect(await code(kind == nil ? file.deletingLastPathComponent().path : file.path, kind: kind) == "asset.wrongKind", "\(path)")
        }
        // The question would show another path than the real one.
        for folder in ["a\nFile: b", "a\u{202E}b", "a\u{2028}b"] { #expect(await code(try b.write("Art/\(folder)/A.note", "x").path) == "asset.unclearPath") }
        #expect(await run(b, "asset.link", ["file": .string(try b.write("Art/日本 é 👩‍🎨/Fine.note", "x").path)], dryRun: true).ok)
        // A folder that holds a link could bring in files from anywhere.
        let box = try b.write("Art/C.box/part", "x").deletingLastPathComponent()
        try FileManager.default.createSymbolicLink(at: box.appending(path: "more"), withDestinationURL: b.base)
        #expect(await code(box.path) == "asset.hasLinks")

        let kind = commandFakes.assetKinds[0], project = try ProjectStore.realPath(b.project)
        func system(_ path: String) -> String? {
            do { _ = try LinkApprovals.check(URL(filePath: path), AssetKind(id: "k", fileExtension: (path as NSString).pathExtension, isFolder: false, inspect: kind.inspect), project: project); return nil } catch { return CommandError(wrapping: error).code }
        }
        for path in ["/etc/passwd", "/System/Library/CoreServices/SystemVersion.plist", "/SYSTEM/Library/CoreServices/SystemVersion.plist", "/usr/bin/true", "/bin/ls"] {
            #expect(system(path) == "asset.systemFolder", "\(path)")
        }
        #expect(await run(b, "asset.list").result["assets"] == [])
    }

    /// What goes to others names the file, and not the folders of this person.
    @Test func anExportDoesNotShowThePath() async throws {
        let b = try CommandBench()
        #expect(await b.cli("project", "init", b.project.path).code == 0)
        _ = try b.write("Game/Profiles/all.json", #"{"name":"all","upAxis":"y","units":"m","normalY":"+y","formats":{"note":["txt","source"]},"layout":"{name}"}"#)
        let file = try b.write("Jane Doe/Rock.note", "hi")
        #expect(await run(b, "asset.link", ["file": .string(file.path)]).ok)
        let done = await run(b, "project.export", ["profile": "all"], .agent)
        #expect(done.ok && done.outputs.count == 3, "\(done)")
        let folder = b.project.appending(path: "Exports/all/Export/Rock")
        #expect(try String(contentsOf: folder.appending(path: "Rock.note"), encoding: .utf8) == "hi")
        let origin = try String(contentsOf: folder.appending(path: "origin.json"), encoding: .utf8)
        #expect(!origin.contains("Jane Doe") && !origin.contains(b.base.lastPathComponent), "\(origin)")
        let source = try JSONDecoder().decode(JSONValue.self, from: Data(origin.utf8))["sources"]?.arrayValue?.first
        #expect(try source?["linked"] == true && source?["file"] == "Rock.note" && source?["sha256"] == .string(FileHash.sha256(of: file)))
        #expect(source?["path"] == nil)
        // The help says that project.json does show it.
        #expect(await b.cli("asset", "link", "--help").out.contains("everyone who gets the project"))
    }

    // MARK: Pictures

    /// The next command opens the project again, which empties the staging folder.
    @Test func aPreviewIsStillThereAfterTheNextCommand() async throws {
        let b = try CommandBench()
        #expect(await b.cli("project", "init", b.project.path).code == 0)
        #expect(await run(b, "asset.import", ["file": .string(try b.write("Rock.note", "hi").path)]).ok)
        let picture = await run(b, "asset.preview", ["asset": "Rock"], .agent)
        let path = try #require(picture.result["path"]?.stringValue)
        #expect(await run(b, "asset.list", [:], .agent).ok)
        #expect(try Data(contentsOf: URL(filePath: path)).starts(with: [0x89, 0x50]))
        #expect(picture.outputs.first?.path.hasPrefix(".gametools/previews/") == true)
        #expect(await run(b, "asset.preview", ["asset": "Rock"], .agent).result["path"] == .string(path))
    }

    @Test func onlySoManyPicturesPileUp() async throws {
        let b = try CommandBench()
        #expect(await b.cli("project", "init", b.project.path).code == 0)
        let store = try await ProjectStore.open(at: b.project), folder = b.project.appending(path: ".gametools/previews")
        func save(_ text: String, files: Int = 5, bytes: Int64 = 1000) throws -> String {
            try PreviewFiles.save(Data(text.utf8), label: "p", store, keepFiles: files, keepBytes: bytes).path
        }
        func age(_ path: String, _ seconds: Double) throws {
            try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-seconds)], ofItemAtPath: b.project.appending(path: path).path)
        }
        func there() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: folder.path).map { ".gametools/previews/" + $0 }) }
        var paths: [String] = []
        for i in 0..<5 { paths.append(try save("\(i)")); try age(paths[i], Double(100 - i)) }
        try Data("mine".utf8).write(to: folder.appending(path: "notes.txt"))
        // Looked at again, so it is new again, and the one after it is the oldest.
        #expect(try save("0") == paths[0])
        let sixth = try save("5")
        #expect(try there() == Set([paths[0], paths[2], paths[3], paths[4], sixth, ".gametools/previews/notes.txt"]))
        // By size. The one just asked for always stays.
        let large = try save(String(repeating: "x", count: 2000))
        #expect(try there() == [large, ".gametools/previews/notes.txt"])
        // Damaged by someone: written again.
        try Data("broken".utf8).write(to: b.project.appending(path: large))
        #expect(try save(String(repeating: "x", count: 2000)) == large)
        #expect(try Data(contentsOf: b.project.appending(path: large)).count == 2000)
        // A received project could have a link there.
        try FileManager.default.removeItem(at: folder)
        let elsewhere = try b.write("elsewhere/keep.png", "theirs").deletingLastPathComponent()
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: elsewhere)
        #expect(throws: CommandError.self) { try save("7", files: 1) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path) == ["keep.png"])
        await store.close()
    }
}
