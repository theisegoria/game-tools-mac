import Foundation
import GTCore
import HapticComposerKit
import Testing
@testable import HapticModule

@Suite(.serialized) struct HapticExportTests {
    @Test func projectExport() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "gt-haptic-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        setenv("GAMETOOLS_STATE_DIR", FileManager.default.temporaryDirectory.appending(path: "gt-haptic-state").path, 1)
        let store = try await ProjectStore.create(at: folder)
        let registry = CommandRegistry(modules: [ProjectModule.self, HapticModule.self])
        func run(_ name: String, _ input: JSONValue) async throws -> CommandAnswer {
            let a = await registry.run(name, input: input, context: CommandContext(caller: .cli, project: store, jobs: nil))
            if let e = a.error { throw e }
            return a
        }
        func hash(_ path: String) throws -> String { try FileHash.sha256(of: folder.appending(path: "Exports/\(path)")) }
        _ = try await run("haptic.create", ["name": "Contacts"])
        _ = try await run("project.export", ["profile": "generic", "name": "One"])
        _ = try await run("project.export", ["profile": "generic", "name": "Two"])
        #expect(try hash("generic/One") == hash("generic/Two"))
        _ = try await run("haptic.export", ["rules": "Contacts"])
        #expect(try hash("generic/One/haptic/Contacts/Contacts.tactilelibrary") == hash("haptic/Contacts.tactilelibrary"))

        // Every format, against the tool's own command.
        let formats = ["s8", "tactilepattern", "tactiletrigger"]
        try FileManager.default.createDirectory(at: folder.appending(path: "Profiles"), withIntermediateDirectories: true)
        let json: JSONValue = ["name": "all", "upAxis": "y", "units": "m", "normalY": "+y", "layout": "{name}", "formats": ["haptic": .array((["source"] + formats).map(JSONValue.string))]]
        try json.data().write(to: folder.appending(path: "Profiles/all.json"))
        _ = try await run("project.export", ["profile": "all"])
        for format in formats {
            _ = try await run("haptic.render", ["rules": "Contacts", "format": .string(format)])
            #expect(try hash("all/Export/Contacts/Contacts.\(format)") == hash("haptic/Contacts.\(format)"), "\(format)")
        }
        #expect(try hash("all/Export/Contacts/Contacts.hapticrules") == (await store.assets()[0].sha256))
        let note = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: folder.appending(path: "Exports/all/Export/Contacts/origin.json")))
        #expect(note["commercialUse"] == "unknown" && note["tool"]?["version"]?.stringValue == Studio.version)

        // Blender has no use for touch rules, so there is nothing to export.
        let none = await registry.run("project.export", input: ["profile": "blender"], context: CommandContext(caller: .cli, project: store, jobs: nil))
        #expect(none.error?.code == "export.nothing")
        await store.close()
    }
}
