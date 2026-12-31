import AppKit
import Foundation
import GTCore
import GTShell
@testable import HapticEditor
import StudioEditors
import SwiftUI
import Testing
@testable import GTApp

/// What a person sets fills in the app's forms and nothing else.
@Suite(.serialized) @MainActor struct SettingsTests {
    /// Settings of its own, so that a test never sees or changes real ones.
    private func open(_ place: Place, _ values: [String: Any]) async throws -> (session: ProjectSession, forget: () -> Void) {
        let name = "gt-settings-\(UUID().uuidString)", store = try #require(UserDefaults(suiteName: name))
        for (key, value) in values { store.set(value, forKey: key) }
        var environment = place.environment()
        environment.defaults = store
        return (try await ProjectSession.open(at: place.project, environment: environment), { store.removePersistentDomain(forName: name) })
    }
    private func form(_ session: ProjectSession, _ name: String, _ preset: [String: JSONValue] = [:]) throws -> CommandFormModel {
        session.form = nil
        session.openForm(name, preset: preset)
        return try #require(session.form)
    }
    private typealias Key = FormDefaults.Key

    @Test func settingsFillInForms() async throws {
        let place = try await Place(); defer { place.clean() }
        let (session, forget) = try await open(place, [Key.engine: "blender", Key.minutes: 60.0, Key.materialPreset: "red-brick", Key.green: "down"]); defer { forget() }
        #expect(try form(session, "project.export").text["profile"] == "blender")
        #expect(try form(session, "material.import").text["preset"] == "red-brick")
        #expect(try form(session, "cloth.train").text["minutes"] == "60")
        // What a form is opened for wins, such as the time of a run that is resumed.
        #expect(try form(session, "cloth.train", ["minutes": 5]).text["minutes"] == "5")
        #expect(try form(session, "project.export", ["profile": "generic"]).text["profile"] == "generic")
        // Changing a material is something else than making one.
        #expect(try form(session, "material.derive").text["preset"] == nil)
        await session.close()
    }

    @Test func withoutSettingsAFormIsAsBefore() async throws {
        let place = try await Place(); defer { place.clean() }
        let (session, forget) = try await open(place, [:]); defer { forget() }
        #expect(try form(session, "project.export").text["profile"] == nil)
        #expect(try form(session, "material.import").text["preset"] == nil)
        #expect(try form(session, "cloth.train").text["minutes"] == "240")
        #expect(try form(session, "material.export").text["green"] == nil)
        await session.close()
    }

    @Test func aStoredValueNoFieldTakesIsIgnored() async throws {
        let place = try await Place(); defer { place.clean() }
        let (session, forget) = try await open(place, [Key.engine: "", Key.minutes: 1e9, Key.materialPreset: "nonsense", Key.green: "sideways"]); defer { forget() }
        #expect(try form(session, "project.export").text["profile"] == nil)
        #expect(try form(session, "cloth.train").text["minutes"] == "240")
        #expect(try form(session, "material.import").text["preset"] == nil)
        #expect(try form(session, "material.export").text["green"] == nil)
        await session.close()
    }

    /// The commands refuse these pairs, so a value nobody typed must not be the reason that a form fails.
    @Test func aFilledInValueMakesRoom() async throws {
        let place = try await Place(); defer { place.clean() }
        let (session, forget) = try await open(place, [Key.engine: "blender", Key.green: "down"]); defer { forget() }
        let project = try form(session, "project.export")
        project.text["profileFile"] = "/nowhere/mine.json"
        #expect(project.text["profile"] == nil)
        project.text["profileFile"] = nil
        #expect(project.text["profile"] == "blender")
        project.text["profile"] = "generic"
        project.text["profileFile"] = "/nowhere/mine.json"
        #expect(project.text["profile"] == "generic")

        let material = try form(session, "material.export")
        for (format, green) in [("unreal", "down"), ("glb", nil), ("minecraft-labpbr", nil), ("unity", "down")] as [(String, String?)] {
            material.text["format"] = format
            #expect(material.text["green"] == green, "\(format)")
        }
        // Whoever emptied it or chose the other direction meant it.
        material.text["green"] = ""
        material.text["format"] = "godot"
        #expect(material.text["green"] == "")
        material.text["green"] = "up"
        material.text["format"] = "unreal"
        #expect(material.text["green"] == "up")
        // A form may also open on a format that fixes the direction.
        #expect(try form(session, "material.export", ["format": "glb"]).text["green"] == nil)
        #expect(try form(session, "material.export", ["format": "unreal"]).text["green"] == "down")
        await session.close()
    }

    @Test func commandsAndApprovalsDontReadSettings() async throws {
        let place = try await Place(); defer { place.clean() }
        let (session, forget) = try await open(place, [Key.engine: "blender", Key.minutes: 480.0, Key.materialPreset: "red-brick", Key.green: "down"]); defer { forget() }
        let picture = JSONValue.string(try place.picture().path)
        #expect(await session.run("project.export", input: [:], dryRun: true).error?.code == "usage.missing")
        let made = await session.run("material.import", input: ["picture": picture])
        #expect(made.ok && made.warnings.contains { $0.contains("No preset was given") }, "\(made)")
        let export = await session.run("material.export", input: ["material": "Brick", "format": "unreal"], dryRun: true)
        #expect(export.ok && !export.warnings.contains { $0.contains("normals") }, "\(export)")
        // The longest time in Settings lets nothing run by itself.
        let request = OwnerRequest(command: "texture.train", input: ["material": "Brick", "length": "preview", "maxSize": 64], caller: .agent)
        let id = try #require(try await OwnerClient(project: place.project).send(request, timeout: .seconds(20))?.job)
        try await until(5, "waiting") { session.model.jobs.first { $0.id == id }?.state == .waitingForApproval }
        #expect(place.asked == [id])
        session.perform(.cancelJob(id))
        try await until(10, "canceled") { session.model.jobs.first { $0.id == id }?.state == .canceled }
        await session.close()
    }

    @Test func aMaterialCanOpenWithTheAdvancedControls() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        try #require(await session.run("material.import", input: ["picture": .string(try place.picture().path)]).ok)
        await session.refreshNow()
        let id = try #require(session.model.assets.first?.id), context = try #require(session.context(of: id))
        for isOpen in [true, false] {
            let tab = MaterialTab(context, opensAdvanced: isOpen)
            #expect(tab.material.advanced == isOpen)
            tab.close()
        }
        await session.close()
    }

    /// The studios read these names from the defaults of the app they run in. If a tool renames one, the switch would do nothing.
    @Test func theStudiosKnowTheSwitch() throws {
        let tools = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../..").standardizedFileURL
        for tool in ["Neural Light Studio", "Neural Skin Studio", "Neural Motion Studio", "Terrain Studio", "Voxel Octree Baker", "Face Animation Studio"] {
            let code = try String(contentsOf: tools.appending(path: "\(tool)/App/Editor.swift"), encoding: .utf8)
            #expect(code.contains("@AppStorage(\"\(Key.hints)\")") && code.contains("@AppStorage(\"\(Key.metrics)\")"), "\(tool)")
        }
    }

    /// The studio's view goes away with its tab, and comes back a moment later. The edits and the page belong to the editor.
    @Test func aStudioKeepsEverythingWhileAnotherTabIsInFront() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let first = try await session.importHaptic(), second = try await session.importHaptic(name: "Other")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: ShellWindow(model: session.model))
        window.contentView = view
        defer { window.contentView = nil }
        func show(_ id: String) async throws {
            session.model.open(id)
            for _ in 0..<4 { view.layoutSubtreeIfNeeded(); try await pause(.milliseconds(60)) }
        }
        try await show(first)
        let editor = try #require(try session.openEditor(first)?.editor)
        try session.edit(first, mass: 3)
        editor.pane = 1
        try await until(5, "unsaved") { session.unsaved == [first] }
        for _ in 0..<2 { try await show(second); try await show(first) }
        #expect(try session.openEditor(first)?.editor === editor && editor.pane == 1)
        #expect(try session.mass(first) == 3 && session.unsaved == [first])
        await session.close()
    }
}
