import Foundation
import GTCore
import HapticComposerKit
import Testing
@testable import HapticModule

private let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../../Haptic Composer/Examples").standardizedFileURL

/// A real project in a temporary folder.
private struct Bench {
    let folder: URL
    let store: ProjectStore
    let registry = CommandRegistry(modules: [HapticModule.self])

    init() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "gt-haptic-\(UUID().uuidString)")
        setenv("GAMETOOLS_STATE_DIR", FileManager.default.temporaryDirectory.appending(path: "gt-haptic-state").path, 1)
        store = try await ProjectStore.create(at: folder)
    }
    func run(_ name: String, _ input: JSONValue, dry: Bool = false, allowRead: [URL]? = nil) async -> CommandAnswer {
        await registry.run(name, input: input, context: CommandContext(caller: allowRead == nil ? .cli : .agent, project: store, jobs: nil, dryRun: dry, allowRead: allowRead))
    }
    func file(_ path: String) -> URL { folder.appending(path: path) }
    func close() async { await store.close(); try? FileManager.default.removeItem(at: folder) }
}

@Suite(.serialized) struct HapticModuleTests {
    @Test func commandListIsSoundAndSafe() {
        let registry = CommandRegistry(modules: [HapticModule.self])
        #expect(registry.problems(plainText: ["haptic.render.profile", "haptic.render.name", "haptic.export.profile", "haptic.export.name"]) == [])
        #expect(registry.commands.map(\.name) == ["haptic.check", "haptic.create", "haptic.export", "haptic.inspect", "haptic.render", "haptic.set"])
        #expect(registry.commands.allSatisfy { $0.effect == .read || $0.effect == .write })
        #expect(HapticModule.descriptor.toolVersion == Studio.version)
    }

    /// Rules that stay outside the project: this tool reads them only where a person agreed, and what it writes doesn't show the folders.
    @Test func linkedRules() async throws {
        let b = try await Bench()
        _ = await b.run("haptic.create", ["name": "Contacts"])
        let private_ = b.folder.appending(path: "Jane Doe", directoryHint: .isDirectory), file = private_.appending(path: "Rain.hapticrules")
        try FileManager.default.createDirectory(at: private_, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: b.file("Assets/Contacts.hapticrules"), to: file)
        let games = ["Mine", "Received"].map { b.folder.deletingLastPathComponent().appending(path: "gt-linked-\(UUID().uuidString)-\($0)") }
        let yes = FileManager.default.temporaryDirectory.appending(path: "gt-haptic-state/links")
        defer { for url in games + [yes] { try? FileManager.default.removeItem(at: url) } }
        let store = try await ProjectStore.create(at: games[0], kinds: HapticModule.assetKinds)
        _ = try await store.link(file, name: "Rain", kind: "haptic", tool: "haptic", origin: nil, caller: .hand)
        await store.close()
        try FileManager.default.copyItem(at: games[0], to: games[1])
        for (index, game) in games.enumerated() {
            let store = try await ProjectStore.open(at: game, kinds: HapticModule.assetKinds)
            for command in ["haptic.export", "haptic.render", "haptic.inspect", "haptic.set"] {
                let input: JSONValue = command == "haptic.set" ? ["rules": "Rain", "setting": "gain", "value": "0.5"] : ["rules": "Rain"]
                let answer = await b.registry.run(command, input: input, context: CommandContext(caller: .agent, project: store, jobs: nil))
                guard index == 0 else {
                    #expect(answer.error?.code == "asset.notAllowed", "\(command): \(answer)")
                    continue
                }
                if command == "haptic.set" { #expect(!answer.ok); continue }
                #expect(answer.ok, "\(command): \(answer)")
                for output in answer.outputs where output.path.hasSuffix("origin.json") {
                    let text = try String(contentsOf: game.appending(path: output.path), encoding: .utf8)
                    let source = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))["sources"]?.arrayValue?.first
                    #expect(source?["linked"] == true && source?["file"] == "Rain.hapticrules" && !text.contains("Jane Doe"), "\(text)")
                }
            }
            let written = (try? FileManager.default.contentsOfDirectory(atPath: game.appending(path: "Exports").path)) ?? []
            #expect(written.isEmpty == (index == 1))
            await store.close()
        }
        await b.close()
    }

    @Test func createSetUndo() async throws {
        let b = try await Bench()
        let made = await b.run("haptic.create", ["name": "Contacts"])
        #expect(made.ok, "\(made.error as Any)")
        let path = b.file("Assets/Contacts.hapticrules")
        let original = try Data(contentsOf: path)
        #expect(try made.outputs == [OutputFile(path: "Assets/Contacts.hapticrules", size: original.count, sha256: FileHash.sha256(of: path))])

        let set = await b.run("haptic.set", ["rules": "Contacts", "setting": "rule.impact.gain", "value": "1.5"])
        #expect(set.ok && set.result["before"] == .number(1) || set.result["before"] == .int(1), "\(set.error as Any)")
        #expect(try Project.read(Data(contentsOf: path)).bench.rules.first { $0.id == "impact" }?.gain == 1.5)
        #expect(try set.outputs.first?.sha256 == FileHash.sha256(of: path))
        #expect(try await b.store.undo() != nil)
        #expect(try Data(contentsOf: path) == original)
        #expect(try await b.store.redo() != nil)
        #expect(try Data(contentsOf: path) != original)

        for (setting, value) in [("mass", "0.7"), ("bench.b", "stone"), ("bench.kind", "slide"), ("bench.single", "true"), ("material.wood.loss", "0.5"),
                                 ("rule.slide.material", "rubber"), ("rule.slide.tag", "boots"), ("rule.slide.tag", "any")] {
            let answer = await b.run("haptic.set", ["rules": "Contacts", "setting": .string(setting), "value": .string(value)])
            #expect(answer.ok && answer.result["changed"] == true, "\(setting): \(answer.error as Any)")
        }
        let same = await b.run("haptic.set", ["rules": "Contacts", "setting": "mass", "value": "0.7"])
        #expect(same.ok && same.result["changed"] == false && same.outputs.isEmpty)
        let facts = await b.run("haptic.inspect", ["rules": "Contacts"])
        #expect(facts.result["facts"]?["controls"]?["mass"]?.doubleValue == 0.7)
        #expect(facts.result["facts"]?["bench"]?["b"] == "stone")
        await b.close()
    }

    @Test func historyInsideTheFileSurvives() async throws {
        let b = try await Bench()
        let source = examples.appending(path: "History.hapticrules")
        let made = await b.run("haptic.create", ["name": "Old", "from": .string(source.path)])
        #expect(made.ok, "\(made.error as Any)")
        let path = b.file("Assets/Old.hapticrules")
        #expect(try Data(contentsOf: path) == Data(contentsOf: source))
        let before = try HistoryTimeline(data: Data(contentsOf: path), tool: Studio.cli)
        let set = await b.run("haptic.set", ["rules": "Old", "setting": "gain", "value": "0.4"])
        #expect(set.ok, "\(set.error as Any)")
        var after = try HistoryTimeline(data: Data(contentsOf: path), tool: Studio.cli)
        try after.verify()
        #expect(after.enrolled && after.undoName == "Set gain" && after.cursor == before.cursor + 1)
        try after.undo()
        #expect(after.current == before.current)
        let check = await b.run("haptic.check", ["rules": "Old"])
        #expect(check.ok, "\(check.error as Any)")
        await b.close()
    }

    @Test func rendersMatchTheToolsOwnCommand() async throws {
        let b = try await Bench()
        let contacts = examples.appending(path: "ContactBench.json")
        _ = await b.run("haptic.create", ["name": "Contacts"])
        let made = await b.run("haptic.render", ["rules": "Contacts", "contacts": .string(contacts.path)])
        #expect(made.ok, "\(made.error as Any)")
        let own = b.folder.deletingLastPathComponent().appending(path: "gt-own-\(UUID().uuidString).s8")
        defer { try? FileManager.default.removeItem(at: own) }
        _ = try Engine.run(["render", b.file("Assets/Contacts.hapticrules").path, "--events", contacts.path, "--out", own.path])
        let bytes = try Data(contentsOf: b.file("Exports/haptic/Contacts.s8"))
        #expect(try !bytes.isEmpty && bytes == Data(contentsOf: own))
        #expect(made.outputs.map(\.path) == ["Exports/haptic/Contacts.s8", "Exports/haptic/Contacts.s8.origin.json"])
        for output in made.outputs {
            #expect(try FileHash.sha256(of: b.file(output.path)) == output.sha256)
        }
        let again = await b.run("haptic.render", ["rules": "Contacts"])
        #expect(again.error?.code == "export.exists")
        #expect(try Data(contentsOf: b.file("Exports/haptic/Contacts.s8")) == bytes)
        for format in ["tactilepattern", "tactiletrigger"] {
            let answer = await b.run("haptic.render", ["rules": "Contacts", "format": .string(format), "name": "Other"])
            #expect(answer.ok, "\(answer.error as Any)")
        }
        let library = await b.run("haptic.export", ["rules": "Contacts", "contacts": .string(contacts.path)])
        #expect(library.ok, "\(library.error as Any)")
        #expect(library.outputs.contains { $0.path == "Exports/haptic/Contacts.tactilelibrary/index.json" })
        await b.close()
    }

    /// A project file can link to files beside it. The copy in the project leaves them behind, and says so.
    @Test func linkedFilesAreNamed() async throws {
        let b = try await Bench(), file = b.folder.appending(path: "Linked.\(Studio.projectExtension)"), beside = b.folder.appending(path: "notes.txt")
        try Data("Notes".utf8).write(to: beside)
        var history = try HistoryTimeline(data: Project().encoded(), tool: Studio.cli)
        history.enable()
        try history.link(HistoryReference.make(file: beside, relativeTo: file, kind: "notes", role: "notes"))
        try history.encoded().write(to: file)
        for dry in [true, false] {
            let made = await b.run("haptic.create", ["name": "Copy", "from": .string(file.path)], dry: dry)
            #expect(made.ok && made.warnings.filter { $0.contains("not copied: notes.txt") }.count == 1, "\(made)")
        }
        #expect(await b.run("haptic.create", ["name": "New"]).warnings.allSatisfy { !$0.contains("not copied") })
        await b.close()
    }

    /// The origin file says as much as the one of project.export.
    @Test func exportsSayWhereTheyComeFrom() async throws {
        let b = try await Bench()
        #expect(await b.run("haptic.create", ["name": "One"]).ok)
        let asset = try await b.store.asset("One")
        let made = await b.run("haptic.export", ["rules": "One"])
        checkOrigin(made.result["origin"], of: asset, by: HapticModule.descriptor)
        // Touch rules have neither axes nor lengths.
        #expect(made.result["origin"] != nil && made.result["origin"]?["data"] == nil, "\(made)")
        await b.close()
    }

    @Test func dryRunsWriteNothing() async throws {
        let b = try await Bench()
        #expect(await b.run("haptic.create", ["name": "Contacts"], dry: true).ok)
        #expect(await b.store.assets().isEmpty)
        _ = await b.run("haptic.create", ["name": "Contacts"])
        func tree() throws -> [String] { try FileManager.default.subpathsOfDirectory(atPath: b.folder.path).sorted() }
        let before = try tree(), bytes = try Data(contentsOf: b.file("Assets/Contacts.hapticrules"))
        for (name, input) in [("haptic.set", ["rules": "Contacts", "setting": "mass", "value": "2"]),
                              ("haptic.render", ["rules": "Contacts"]), ("haptic.export", ["rules": "Contacts"])] as [(String, JSONValue)] {
            let answer = await b.run(name, input, dry: true)
            #expect(answer.ok && answer.outputs.isEmpty, "\(name): \(answer.error as Any)")
        }
        #expect(try tree() == before)
        #expect(try Data(contentsOf: b.file("Assets/Contacts.hapticrules")) == bytes)
        await b.close()
    }

    @Test func badInputIsUsage() async throws {
        let b = try await Bench()
        _ = await b.run("haptic.create", ["name": "Contacts"])
        let bad = b.folder.deletingLastPathComponent().appending(path: "gt-bad-\(UUID().uuidString).json")
        try Data("{\"schemaVersion\":1,\"events\":[]}".utf8).write(to: bad)
        defer { try? FileManager.default.removeItem(at: bad) }
        let cases: [(String, JSONValue, String)] = [
            ("haptic.set", ["rules": "Contacts", "setting": "mass", "value": "900"], "usage.outOfRange"),
            ("haptic.set", ["rules": "Contacts", "setting": "detent", "value": "3.5"], "usage.wrongType"),   // the tool would play 4
            ("haptic.set", ["rules": "Contacts", "setting": "mass", "value": "heavy"], "usage.wrongType"),
            ("haptic.set", ["rules": "Contacts", "setting": "colour", "value": "1"], "usage.unknownSetting"),
            ("haptic.set", ["rules": "Contacts", "setting": "rule.none.gain", "value": "1"], "usage.noSuchRule"),
            ("haptic.set", ["rules": "Contacts", "setting": "rule.impact.material", "value": "cheese"], "usage.noSuchMaterial"),
            ("haptic.create", ["name": "a/b"], "usage.badName"),
            ("haptic.create", ["name": "New", "contacts": .string(bad.path)], "usage.badContacts"),
            ("haptic.create", ["name": "New", "from": .string(bad.path)], "usage.wrongFile"),
            ("haptic.render", ["rules": "Contacts", "format": "wav"], "usage.badChoice"),
        ]
        for (name, input, code) in cases {
            let answer = await b.run(name, input)
            #expect(answer.error?.code == code)
            #expect(answer.exitCode == 64)
        }
        #expect(await b.run("haptic.create", ["name": "Contacts"]).error?.code == "asset.exists")
        #expect(await b.run("haptic.inspect", ["rules": "Nothing"]).error?.code == "asset.notFound")
        let outside = await b.run("haptic.create", ["name": "New", "from": .string(examples.appending(path: "Sample.hapticrules").path)], allowRead: [])
        #expect(outside.error?.code == "path.notAllowed")
        await b.close()
    }

    @Test func outsideChangesAreNotOverwritten() async throws {
        let b = try await Bench()
        _ = await b.run("haptic.create", ["name": "Contacts"])
        var other = Project()
        other["mass"] = 4
        let path = b.file("Assets/Contacts.hapticrules")
        try other.encoded().write(to: path)
        #expect(await b.run("haptic.set", ["rules": "Contacts", "setting": "gain", "value": "0.5"]).error?.code == "asset.changedOutside")
        #expect(try Project.read(Data(contentsOf: path)) == other)
        await b.close()
    }

    /// The tool adds optional fields without a new version number, so a file of a newer version opens here. Saving it must not drop them.
    @Test func fieldsOfANewerVersionAreNotDropped() async throws {
        let files = samples(in: examples, Studio.projectExtension)
        var levels = Set<String>()
        for file in files {
            levels.formUnion(try checkUnknownFields(in: RuleFile(file).history.current, file.lastPathComponent) { try Project.read($0).encoded() })
        }
        #expect(files.count >= 5 && levels.contains("") && levels.count >= 2, "\(files.count) files, \(levels.sorted())")

        let b = try await Bench()
        let newer = b.folder.appending(path: "Newer.\(Studio.projectExtension)")
        try JSONDecoder().decode(JSONValue.self, from: Project().encoded()).adding("addedLater", ["amount": 0.5]).data().write(to: newer)
        #expect(await b.run("haptic.create", ["name": "Newer", "from": .string(newer.path)], allowRead: [newer]).ok)
        let stored = b.file("Assets/Newer.\(Studio.projectExtension)")
        #expect(try Data(contentsOf: stored) == Data(contentsOf: newer))
        for dry in [true, false] {
            let error = await b.run("haptic.set", ["rules": "Newer", "setting": "mass", "value": "2"], dry: dry).error
            #expect(error?.code == "asset.newerVersion" && error?.message.contains("addedLater") == true, "\(error as Any)")
        }
        #expect(try Data(contentsOf: stored) == Data(contentsOf: newer))
        await b.close()
    }

    @Test func everyExampleOpensAndChecks() async throws {
        let b = try await Bench()
        for name in ["Sample", "Press", "States", "Tuned", "History"] {
            let made = await b.run("haptic.create", ["name": .string(name), "from": .string(examples.appending(path: name + ".hapticrules").path)])
            #expect(made.ok, "\(name): \(made.error as Any)")
            let check = await b.run("haptic.check", ["rules": .string(name)])
            #expect(check.ok && check.warnings.isEmpty, "\(name): \(check.error as Any) \(check.warnings)")
        }
        #expect(await b.run("haptic.render", ["rules": "States", "format": "tactilepattern"]).error?.code == "haptic.cannotRender")
        await b.close()
    }
}
