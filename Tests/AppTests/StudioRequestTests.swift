import AppKit
import Foundation
import GTShell
import SwiftUI
import Synchronization
import struct TerrainStudioKit.HistoryTimeline
import struct TerrainStudioKit.Project
import enum TerrainStudioKit.Studio
import Testing
@testable import ClothEditor
@testable import FaceEditor
@testable import GTApp
@testable import GTCore
@testable import HapticEditor
@testable import LightEditor
@testable import LinkModule
@testable import MotionEditor
@testable import SkinEditor
@testable import TerrainEditor
@testable import VoxelEditor

/// What the studios' own buttons do in the app. Nothing is sent to a real game, and no panel or window comes up.
@MainActor @Suite(.serialized) struct StudioRequestTests {
    private let seven = ["face", "haptic", "light", "motion", "skin", "terrain", "voxel"]

    /// An edit as the studio makes it. Only the document's type differs.
    private func rename(_ editor: any FileEditor, _ name: String) throws {
        let undo = editor.undoManager
        switch editor {
        case let e as StudioFileEditor<FaceEditorHost>: let d = try #require(e.host.model.document); var p = d.project; p.name = name; d.change(p, undo: undo, name: "Rename")
        case let e as StudioFileEditor<HapticEditorHost>: let d = try #require(e.host.model.document); var p = d.project; p.name = name; d.change(p, undo: undo, name: "Rename")
        case let e as StudioFileEditor<LightEditorHost>: let d = try #require(e.host.model.document); var p = d.project; p.name = name; d.change(p, undo: undo, name: "Rename")
        case let e as StudioFileEditor<MotionEditorHost>: let d = try #require(e.host.model.document); var p = d.project; p.name = name; d.change(p, undo: undo, name: "Rename")
        case let e as StudioFileEditor<SkinEditorHost>: let d = try #require(e.host.model.document); var p = d.project; p.name = name; d.change(p, undo: undo, name: "Rename")
        case let e as StudioFileEditor<TerrainEditorHost>: let d = try #require(e.host.model.document); var p = d.project; p.name = name; d.change(p, undo: undo, name: "Rename")
        case let e as StudioFileEditor<VoxelEditorHost>: let d = try #require(e.host.model.document); var p = d.project; p.name = name; d.change(p, undo: undo, name: "Rename")
        default: Issue.record("No studio: \(editor)")
        }
    }
    private func buttons(_ session: ProjectSession, _ id: String) throws -> any StudioButtons {
        try #require(try session.openEditor(id)?.editor as? any StudioRequests).buttons
    }
    private func make(_ session: ProjectSession, _ kind: String, _ name: String) async throws -> String {
        if kind == "haptic" { return try await session.importHaptic(name: name) }
        let answer = await session.run("\(kind).create", input: ["name": .string(name)])
        try #require(answer.ok, "\(kind): \(String(describing: answer.error))")
        await session.refreshNow()
        return try #require(session.model.assets.first { $0.name == name }?.id)
    }
    /// Stands in for what a finished job adds. Only its kind and its source count here.
    @discardableResult
    private func finish(_ session: ProjectSession, _ kind: String, _ name: String, from id: String) async throws -> String {
        let source = try #require(await session.store.assets().first { $0.id == id })
        let staged = try await session.store.stagingFolder().appending(path: "\(name).\(kind)")
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        try Data(name.utf8).write(to: staged.appending(path: "Result"))
        let made = try await session.store.add(staged: staged, name: name, kind: kind, tool: source.tool, origin:
            Origin(command: "test", settings: .object([:]), sources: [AssetSource(asset: id, sha256: source.sha256, role: source.kind)]), caller: .hand)
        await session.refreshNow()
        return made.id
    }
    private func question(_ session: ProjectSession) async throws -> Question {
        try await until(10, "a question") { !session.questions.isEmpty }
        return try #require(session.questions.first)
    }

    private func press(_ button: (() -> Void)?) {
        if let button { button() } else { Issue.record("The button does nothing") }
    }
    private func export(_ buttons: any StudioButtons, _ values: [String: String]) {
        if let ask = buttons.onExport { ask(values) } else { Issue.record("The export goes nowhere") }
    }

    // MARK: Saving

    /// Before, an edit made while the file was written counted as saved, because the editor asked itself again what it held.
    @Test func editsMadeDuringASaveStayUnsaved() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        for kind in seven {
            let id = try await make(session, kind, "\(kind) one"), open = try #require(try session.openEditor(id)), editor = open.editor
            try rename(editor, "First")
            let snapshot = try editor.snapshot(), file = place.folder.appending(path: "\(kind).copy")
            try snapshot.write(to: file)
            try rename(editor, "Second")
            try editor.markSaved(snapshot, at: file)
            #expect(editor.isDirty, "\(kind): the second edit counts as saved")
            while editor.undoManager.canUndo { editor.undoManager.undo() }
            #expect(editor.isDirty, "\(kind): the file has the first edit, and the editor has none")
        }
        await session.close()
    }

    // MARK: Send to Game

    @Test func theStudiosButtonDoesWhatTheMenuDoes() async throws {
        let place = try await Place(); defer { place.clean() }
        let root = place.folder.appending(path: "Link")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try await LinkChannel.$testRoot.withValue(root) { try await sendFromStudios(place, root) }
    }
    private func sendFromStudios(_ place: Place, _ root: URL) async throws {
        let session = try await place.open()
        func sent() -> [String] { (try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? [] }

        // A terrain asks, also right after an edit. Saving never sends.
        let valley = try await make(session, "terrain", "Valley"), terrain = try buttons(session, valley)
        try rename(try #require(try session.openEditor(valley)?.editor), "Hills")
        #expect(await session.save(valley))
        try await Task.sleep(for: .milliseconds(300))
        #expect(sent().isEmpty && session.questions.isEmpty)
        try rename(try #require(try session.openEditor(valley)?.editor), "Valley")
        #expect(terrain.sendHelp?().isEmpty == false)
        press(terrain.onSend)
        #expect(try await question(session).choices.map(\.id) == ["terrain", "scatter", "cancel"])
        #expect(session.unsaved.isEmpty && sent().isEmpty)
        try session.choose("cancel")

        // A face goes at once.
        let hero = try await make(session, "face", "Hero")
        press(try buttons(session, hero).onSend)
        _ = try await question(session)
        #expect(!sent().isEmpty)
        await session.close()
    }

    @Test func aBakeComesFirst() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        for (kind, product, command) in [("light", "lightbake", "light.bake"), ("voxel", "voxelbake", "voxel.bake"), ("skin", "skintraining", "skin.train")] {
            let id = try await make(session, kind, "\(kind) room"), studio = try buttons(session, id)
            let before = try #require(studio.sendHelp?())
            press(studio.onSend)
            #expect(try await question(session).choices.map(\.id) == ["make", "cancel"], "\(kind)")
            try session.choose("make")
            try await until(10, "the form") { session.form != nil }
            #expect(session.form?.command.name == command && session.form?.text[kind] == id)
            session.form = nil

            // With one, the button says so. After an edit it asks, because the game would get something older.
            let made = try await finish(session, product, "\(kind) made", from: id)
            #expect(studio.sendHelp?() != before, "\(kind)")
            try rename(try #require(try session.openEditor(id)?.editor), "Changed")
            press(studio.onSend)
            let asked = try await question(session)
            #expect(asked.choices.map(\.id) == ["use", "make", "cancel"] && asked.title.contains("\(kind) made"), "\(asked.title)")
            try session.choose("cancel")
            #expect(session.model.asset(made) != nil)
        }
        await session.close()
    }

    // MARK: Export

    @Test func theFormHasWhatWasChosenInTheStudio() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let valley = try await make(session, "terrain", "Valley")
        try rename(try #require(try session.openEditor(valley)?.editor), "Hills")
        export(try buttons(session, valley), ["format": "traversal", "maxGrade": "40", "maxDepth": "300"])
        try await until(10, "the form") { session.form != nil }
        let form = try #require(session.form)
        #expect(form.command.name == "terrain.export" && form.text["terrain"] == valley && form.text["format"] == "traversal")
        #expect(form.text["maxGrade"] == "40" && form.text["maxDepth"] == "300")
        #expect(session.unsaved.isEmpty, "The command reads the file, so the edits must be in it")
        #expect(await form.run(), "\(form.problem ?? "")")
        #expect(FileManager.default.fileExists(atPath: place.project.appending(path: "Exports/terrain").path))
        session.form = nil

        // A switch is a switch in the form too. The studio's own bake is taken, and not the newest one.
        let rock = try await make(session, "voxel", "Rock")
        let shown = try await finish(session, "voxelbake", "Rock A", from: rock)
        try await finish(session, "voxelbake", "Rock B", from: rock)
        let path = try #require(session.url(ofAsset: shown)?.path)
        export(try buttons(session, rock), ["format": "farfield", "level": "3", "merge": "true", "product": path])
        try await until(10, "the form") { session.form != nil }
        #expect(session.form?.text["bake"] == shown && session.form?.flags["merge"] == true && session.form?.text["level"] == "3")
        session.form = nil

        // The solver's pose is a pose of the project. Everything else comes from a training.
        let arm = try await make(session, "skin", "Arm")
        export(try buttons(session, arm), ["format": "obj"])
        try await until(10, "the form") { session.form != nil }
        #expect(session.form?.text["skin"] == arm)
        session.form = nil
        export(try buttons(session, arm), ["format": "glb"])
        #expect(try await question(session).choices.map(\.id) == ["make", "cancel"])
        try session.choose("cancel")

        // A sheet of the studio closes first.
        session.hasStudioSheet = true
        export(try buttons(session, valley), ["format": "maps"])
        try await Task.sleep(for: .milliseconds(200))
        #expect(session.form == nil)
        session.hasStudioSheet = false
        try await until(10, "the form") { session.form != nil }
        #expect(session.form?.text["format"] == "maps")
        session.form = nil
        await session.close()
    }

    @Test func exportStartsWithTheAssetInFront() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let hero = try await make(session, "face", "Hero"), other = try await make(session, "motion", "Hero, running")
        session.model.active = nil
        session.perform(.export)
        #expect(session.form?.command.name == "project.export" && session.form?.text["assets"] ?? "" == "")
        session.form = nil
        session.model.open(hero)
        session.perform(.export)
        #expect(session.form?.text["assets"] == "Hero")
        session.form = nil
        // The list is typed with commas.
        session.model.open(other)
        session.perform(.export)
        #expect(session.form?.text["assets"] == other)
        session.form = nil
        await session.close()
    }

    /// Terrain and Voxel have this shortcut too, and it would be chance which one answers. And most studios set a title of their own.
    @Test func theShortcutAndTheTitleBelongToTheApp() async throws {
        #expect(SwiftUI.KeyboardShortcut.studioExport == nil)
        VoxelEditor.NSSavePanel.answer = { _ in nil }
        defer { VoxelEditor.NSSavePanel.answer = nil }
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        for kind in seven + ["cloth"] {
            let id = try await make(session, kind, "\(kind) one"), editor = try #require(try session.openEditor(id)?.editor)
            session.model.open(id)
            editor.isActive = true
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let content = NSHostingView(rootView: editor.view.frame(width: 1100, height: 700).navigationTitle(Text(verbatim: "Courtyard")))
            content.sceneBridgingOptions = [.title]
            window.contentView = content
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(400))
            let press = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0, windowNumber: window.windowNumber,
                                                     context: nil, characters: "E", charactersIgnoringModifiers: "E", isARepeat: false, keyCode: 14))
            #expect(!window.performKeyEquivalent(with: press), "\(kind) answers")
            #expect(window.title == "Courtyard", "\(kind) sets its own title: \(window.title)")
            window.contentView = nil
        }
        await session.close()
    }

    // MARK: Notices

    @Test func fieldsOfANewerVersionAreNamedWhenAFileOpens() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        for kind in seven {
            let plain = try await make(session, kind, "\(kind) one")
            let file = try #require(session.url(ofAsset: plain))
            var fields = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            fields["fromTheFuture"] = ["depth": 3]
            let newer = place.folder.appending(path: "\(kind) two.\(file.pathExtension)")
            try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]).write(to: newer)
            let answer = await session.run("asset.import", input: ["file": .string(newer.path), "name": .string("\(kind) two")])
            try #require(answer.ok, "\(kind): \(String(describing: answer.error))")
            await session.refreshNow()
            let id = try #require(session.model.assets.first { $0.name == "\(kind) two" }?.id)
            _ = try session.openEditor(id)
            let told = try await question(session)
            #expect(told.message.contains("fromTheFuture") && told.title.contains("\(kind) two"), "\(told.title) \(told.message)")
            try session.choose("ok")
            // Nothing to say about a file of this version.
            _ = try session.openEditor(plain)
        }
        try await Task.sleep(for: .milliseconds(500))
        #expect(session.questions.isEmpty)
        await session.close()
    }

    @Test func aFullHistorySaysSoOnce() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        // A file whose history has room for a few steps only.
        let first = try await make(session, "terrain", "Valley"), file = try #require(session.url(ofAsset: first))
        var history = try TerrainStudioKit.HistoryTimeline(data: Data(contentsOf: file), tool: TerrainStudioKit.Studio.cli)
        history.enable()
        var project = try TerrainStudioKit.Project.read(history.current)
        for n in 1...3 { project.name = "Valley \(n)"; try history.record(project.encoded(), op: "Rename") }
        let budget = try #require((1...4096).lazy.map { $0 * 256 }.first { var small = history; return (try? small.setBudget($0)) != nil })
        try history.setBudget(budget)
        let full = place.folder.appending(path: "Full.\(file.pathExtension)")
        try history.encoded().write(to: full)
        let answer = await session.run("asset.import", input: ["file": .string(full.path), "name": "Full"])
        try #require(answer.ok, "\(String(describing: answer.error))")
        await session.refreshNow()
        let id = try #require(session.model.assets.first { $0.name == "Full" }?.id), editor = try #require(try session.openEditor(id)?.editor)
        func lines() -> Int { session.model.events.filter { $0.text.contains("Full") && $0.command == "asset.save" }.count }
        let before = lines()
        for n in 4...6 { try rename(editor, "Valley \(n)"); try await Task.sleep(for: .milliseconds(50)) }
        #expect(lines() == before + 1)
        await session.close()
    }

    @Test func anotherTrainingIsMentionedBeforeAJob() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let room = try await make(session, "light", "Room"), editor = try #require(try session.openEditor(room)?.editor)
        // In the question that an editor's own button leads to.
        OtherTraining.$testAnswer.withValue({ "Another program is training." }) { editor.onMake?() }
        #expect(try await question(session).message.hasSuffix("Another program is training."))
        try session.choose("cancel")
        OtherTraining.$testAnswer.withValue({ nil }) { editor.onMake?() }
        #expect(try await question(session).message.contains("training") == false)
        try session.choose("cancel")

        // In the row of a job that waits, and in a job's form. It looks again and again, and goes when the training has ended.
        let looks = Mutex(0)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TrainingNote { looks.withLock { $0 += 1 }; return "Another program is training." })
        window.contentView?.layoutSubtreeIfNeeded()
        try await until(5, "a look") { looks.withLock { $0 } > 0 }
        try await until(5, "the sentence") { (window.contentView?.fittingSize.height ?? 0) > 10 }
        window.contentView = nil

        // The real look reads processes and at most one file. It never waits.
        let clock = ContinuousClock.now
        _ = await ProjectSession.trainingWarning()
        #expect(ContinuousClock.now - clock < .seconds(2))
        await session.close()
    }
}
