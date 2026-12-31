import AppKit
import Foundation
import GTCore
import GTShell
import Testing
@testable import GTApp

/// An asset in a window of its own. The windows are stand-ins, so nothing goes on screen.
@Suite(.serialized) @MainActor struct OwnWindowTests {
    private final class Peer: WindowPeer {
        var isSeen = true
        var forward = 0
        func comeForward() { isSeen = true; forward += 1 }
    }
    private final class Defaults: UserDefaults {
        var values: [String: Any] = [:]
        override func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
        override func set(_ value: Any?, forKey key: String) { values[key] = value }
    }
    @MainActor private struct Bench {
        let place: Place, session: ProjectSession
        /// The asset with an own window, and one in a tab.
        let room: String, hall: String
        let editor: TestEditor
        let file: URL
        let main = Peer(), own = Peer()
        /// The windows that were asked for, in order.
        let asked: Asked
        final class Asked { var ids: [String] = [] }
        func edit() { editor.data = Data("edited \(UUID())".utf8) }
    }
    private func bench(_ place: Place, isOut: Bool = true) async throws -> Bench {
        var environment = place.environment()
        environment.catalog.registerFile(kind: "light") { try TestEditor($0) }
        let session = try await ProjectSession.open(at: place.project, environment: environment)
        for name in ["Room", "Hall"] { try #require(await session.run("light.create", input: ["name": .string(name)]).ok) }
        await session.refreshNow()
        @MainActor func id(_ name: String) throws -> String { try #require(session.model.assets.first { $0.name == name }?.id) }
        let room = try id("Room"), hall = try id("Hall")
        session.model.open(hall)
        session.model.open(room)
        let editor = try #require(try session.openEditor(room)?.editor as? TestEditor)
        _ = try session.openEditor(hall)
        let bench = Bench(place: place, session: session, room: room, hall: hall, editor: editor, file: try #require(session.url(ofAsset: room)), asked: .init())
        session.model.showApart = { [asked = bench.asked] in asked.ids.append($0) }
        session.peers[.project] = bench.main
        if isOut { try await moveOut(bench) }
        return bench
    }
    private func moveOut(_ b: Bench) async throws {
        b.session.model.openInWindow(b.room)
        try #require(b.session.model.apart == [b.room])
        b.session.peers[.asset(b.room)] = b.own
        b.session.cameToFront(.asset(b.room))
        try await rest()
    }
    /// SwiftUI does this once the window is off the screen.
    private func closeByButton(_ b: Bench, _ choice: ProjectSession.CloseChoice?) {
        b.session.closeChoices[b.room] = choice
        b.session.windowClosed(of: b.room)
    }
    private func rest() async throws { try await ContinuousClock().sleep(for: .milliseconds(120)) }
    private func question(_ b: Bench) -> Question? { b.session.question(at: .asset(b.room), on: .window) }

    // MARK: Out and back

    @Test func theEditorMovesWithItsEdits() async throws {
        let place = try await Place(); defer { place.clean() }
        let b = try await bench(place, isOut: false), model = b.session.model
        b.edit()
        let edited = b.editor.data
        try await moveOut(b)
        #expect(model.tabs == [b.hall] && model.active == b.hall && b.asked.ids == [b.room])
        #expect(try b.session.openEditor(b.room)?.editor === b.editor && b.editor.data == edited && b.session.unsaved == [b.room])
        // Both are in use now.
        #expect(try b.editor.isActive && b.session.openEditor(b.hall)?.editor.isActive == true)
        // The sidebar and the cards bring the window forward, and make no tab.
        model.open(b.room)
        #expect(b.asked.ids == [b.room, b.room] && model.tabs == [b.hall])
        model.moveBack(b.room)
        try await rest()
        #expect(model.apart.isEmpty && model.tabs == [b.hall, b.room] && model.active == b.room)
        #expect(try b.session.openEditor(b.room)?.editor === b.editor && b.editor.data == edited)
        b.session.discardAll()
        await b.session.close()
    }

    /// Whatever window it is in, there is one editor, one undo history and one save at a time.
    @Test func bothWindowsShareOneEditor() async throws {
        let place = try await Place(); defer { place.clean() }
        let b = try await bench(place, isOut: false), session = b.session, first = b.editor.data
        func change(_ words: String) {
            let old = b.editor.data
            b.editor.undoManager.registerUndo(withTarget: b.editor) { $0.data = old }
            b.editor.data = Data(words.utf8)
        }
        b.editor.undoManager.groupsByEvent = false
        for (words, isOut) in [("in the tab", false), ("in its window", true)] {
            if isOut { try await moveOut(b) }
            b.editor.undoManager.beginUndoGrouping(); change(words); b.editor.undoManager.endUndoGrouping()
        }
        // Every way to ask for the editor gives the same one.
        session.model.open(b.room)
        #expect(try session.openEditor(b.room)?.editor === b.editor && session.editors.count == 2)
        #expect(session.model.tabs + session.model.apart == [b.hall, b.room])

        // Both windows save at the same moment: one step, and no question about a conflict.
        let steps = await session.store.history().count
        async let one = session.save(b.room)
        async let two = session.save(b.room)
        async let all = session.saveAll()
        #expect(await (one, two, all) == (true, true, true))
        #expect(await session.store.history().count == steps + 1 && session.questions.isEmpty)
        #expect(try Data(contentsOf: b.file) == Data("in its window".utf8))

        // Back in the tab, undo goes through both edits.
        session.model.moveBack(b.room)
        try await rest()
        session.undo()
        #expect(b.editor.data == Data("in the tab".utf8) && session.unsaved == [b.room])
        session.undo()
        #expect(b.editor.data == first)
        session.discardAll()
        await session.close()
    }

    /// The view is made anew in the other window, and a draft in its sheet would be lost.
    @Test func nothingMovesUnderASheet() async throws {
        let place = try await Place(); defer { place.clean() }
        let b = try await bench(place, isOut: false), model = b.session.model
        b.session.hasStudioSheet = true
        #expect(!model.mayMove(b.room))
        model.openInWindow(b.room)
        #expect(model.apart.isEmpty && model.active == b.room)
        b.session.hasStudioSheet = false
        try await moveOut(b)
        for sheet in [WindowPlace.asset(b.room), .project] {
            b.session.setStudioSheet(true, on: sheet)
            #expect(!model.mayMove(b.room), "\(sheet)")
            model.moveBack(b.room)
            #expect(model.apart == [b.room] && model.active == b.hall, "\(sheet)")
            b.session.setStudioSheet(false, on: sheet)
        }
        #expect(model.mayMove(b.room))
        await b.session.close()
    }

    @Test func theMenusActOnTheWindowInFront() async throws {
        let place = try await Place(); defer { place.clean() }
        let b = try await bench(place), session = b.session
        #expect(session.frontID == b.room && !session.canSave)
        b.editor.undoManager.registerUndo(withTarget: b.editor) { _ in }
        b.editor.undoManager.setActionName("Move Lamp")
        b.edit()
        let edited = b.editor.data
        #expect(session.canSave)
        try await until(10, "the name") { session.frontUndo == "Move Lamp" }
        // The buttons of the project's window are about its own tab.
        #expect(session.model.undoName != "Move Lamp")
        session.cameToFront(.project)
        #expect(session.frontID == b.hall && !session.canSave && session.frontUndo != "Move Lamp")
        session.cameToFront(.asset(b.room))
        session.undo()
        #expect(!b.editor.undoManager.canUndo)
        session.saveFront()
        try await until(10, "saved") { session.unsaved.isEmpty }
        #expect(try Data(contentsOf: b.file) == edited)
        session.openForm("light.bake")
        #expect(session.sheetPlace == .asset(b.room) && session.form?.text["light"] == b.room)
        #expect(session.covers(.asset(b.room)) && !session.covers(.project))
        await session.close()
    }

    // MARK: Closing

    @Test func closingTheWindowClosesTheAsset() async throws {
        let place = try await Place(); defer { place.clean() }
        let b = try await bench(place), session = b.session, before = try Data(contentsOf: b.file)
        closeByButton(b, nil)
        #expect(session.model.apart.isEmpty && session.model.tabs == [b.hall])
        try await until(10, "the editor is let go") { session.editors[b.room] == nil }

        session.model.open(b.room)
        let second = try #require(try session.openEditor(b.room)?.editor as? TestEditor)
        try await moveOut(b)
        second.data = Data("two".utf8)
        closeByButton(b, .discard)
        #expect(session.unsaved.isEmpty && session.model.apart.isEmpty)
        #expect(try Data(contentsOf: b.file) == before)

        session.model.open(b.room)
        let third = try #require(try session.openEditor(b.room)?.editor as? TestEditor)
        try await moveOut(b)
        third.data = Data("three".utf8)
        closeByButton(b, .save)
        try await until(10, "saved and gone") { session.model.apart.isEmpty }
        #expect(try Data(contentsOf: b.file) == Data("three".utf8) && session.unsaved.isEmpty)
        await session.close()
    }

    @Test func aWindowThatCouldNotBeSavedComesBack() async throws {
        let place = try await Place(); defer { place.clean() }
        let b = try await bench(place), session = b.session
        b.edit()
        let edited = b.editor.data
        try FileManager.default.removeItem(at: b.file)
        closeByButton(b, .save)
        try await until(10, "the reason") { question(b) != nil }
        #expect(session.model.apart == [b.room] && b.asked.ids == [b.room, b.room])
        #expect(b.editor.data == edited && session.unsaved == [b.room])

        // Closed without an answer, the edits go to a tab, and the tab in front stays.
        try session.choose("ok")
        closeByButton(b, nil)
        try await rest()
        #expect(session.model.apart.isEmpty && session.model.tabs == [b.hall, b.room] && session.model.active == b.hall)
        #expect(session.unsaved == [b.room] && b.editor.data == edited)
        session.discardAll()
        await session.close()
    }

    @Test func theProjectTakesItsWindowsAlong() async throws {
        let place = try await Place(); defer { place.clean() }
        var environment = place.environment()
        environment.catalog.registerFile(kind: "light") { try TestEditor($0) }
        let state = AppState(environment: environment, defaults: Defaults(), patience: .milliseconds(100))
        var shown: [URL] = []
        state.showProject = { shown.append($0) }
        let session = try await state.session(at: place.project)
        try #require(await session.run("light.create", input: ["name": "Room"]).ok)
        await session.refreshNow()
        let room = try #require(session.model.assets.first?.id), file = try #require(session.url(ofAsset: room))
        session.model.open(room)
        let editor = try #require(try session.openEditor(room)?.editor as? TestEditor)
        session.model.openInWindow(room)
        #expect(state.openSession(at: place.project) === session)
        editor.data = Data("last".utf8)
        // The one question of the project's window names it.
        #expect(session.hasUnsaved && session.unsavedNames == ["Room"])

        // Closed without an answer: nothing is lost, and both windows are back.
        await state.windowClosed(session).value
        #expect(shown.count == 1 && session.model.apart == [room] && session.unsaved == [room] && editor.data == Data("last".utf8))
        _ = try await state.session(at: place.project)

        // Its file is gone, so saving fails. Everything is as before then, and can be edited again.
        let kept = place.folder.appending(path: "kept")
        try FileManager.default.moveItem(at: file, to: kept)
        session.closeChoice = .save
        let closing = state.windowClosed(session)
        #expect(session.isLeaving && !editor.isActive)
        await closing.value
        #expect(shown.count == 2 && session.model.apart == [room] && session.unsaved == [room] && !session.isLeaving && editor.isActive)

        try FileManager.default.moveItem(at: kept, to: file)
        try session.choose("ok")
        _ = try await state.session(at: place.project)
        session.closeChoice = .save
        await state.windowClosed(session).value
        #expect(session.model.apart.isEmpty && state.openSession(at: place.project) == nil)
        #expect(try Data(contentsOf: file) == Data("last".utf8))
    }

    // MARK: What happens to the asset meanwhile

    @Test func aRemovedAssetClosesItsWindowUnlessItHasEdits() async throws {
        let place = try await Place(); defer { place.clean() }
        let b = try await bench(place), session = b.session
        #expect(await session.act("asset.remove", ["asset": .string(b.room)]))
        await session.refreshNow()
        #expect(session.model.apart.isEmpty)

        #expect(await session.act("project.undo"))
        await session.refreshNow()
        session.model.open(b.room)
        let editor = try #require(try session.openEditor(b.room)?.editor as? TestEditor)
        try await moveOut(b)
        editor.data = Data("mine".utf8)
        // By a person, who is asked over that window.
        session.perform(.remove(b.room))
        try await until(10, "the question") { question(b) != nil }
        #expect(session.question(on: .window) == nil)
        try session.choose("cancel")
        // By an agent. The edits stay, and can be saved as a copy.
        #expect(await session.act("asset.remove", ["asset": .string(b.room)]))
        await session.refreshNow()
        #expect(session.model.apart == [b.room] && session.model.asset(b.room)?.state == .missing && editor.data == Data("mine".utf8))
        #expect(await session.save(b.room) == false)
        try await until(10, "the refusal") { question(b)?.choices.contains { $0.id == "copy" } == true }
        session.discardAll()
        await session.close()
    }

    @Test func aRenamedAssetKeepsItsWindow() async throws {
        let place = try await Place(); defer { place.clean() }
        let b = try await bench(place), session = b.session
        b.edit()
        session.perform(.rename(b.room))
        // Its form is over the asset's window.
        #expect(session.form?.command.name == "asset.rename" && session.sheetPlace == .asset(b.room))
        session.form?.text["name"] = "Attic"
        await session.form?.run()
        session.form = nil
        try await until(10, "the name") { session.model.asset(b.room)?.name == "Attic" }
        #expect(session.model.apart == [b.room] && session.unsaved == [b.room] && session.unsavedNames == ["Attic"])
        #expect(await session.save(b.room))
        await session.close()
    }

    @Test func aChangeOutsideIsAskedAboutInTheWindow() async throws {
        let place = try await Place(); defer { place.clean() }
        let b = try await bench(place), session = b.session, other = try Data(contentsOf: b.file) + Data("\n".utf8)
        b.edit()
        try other.write(to: b.file)
        await session.refreshNow()
        #expect(session.model.asset(b.room)?.state == .changedOutside)
        session.perform(.acceptChange(b.room))
        try await until(10, "the question") { question(b) != nil }
        #expect(session.question(on: .window) == nil)
        try session.choose("reload")
        try await until(10, "reloaded") { session.unsaved.isEmpty && b.editor.data == other }

        // The project's version changes under unsaved edits: the conflict is asked about there too.
        b.edit()
        let folder = try await session.store.stagingFolder(), staged = folder.appending(path: b.file.lastPathComponent)
        try (other + Data("\n".utf8)).write(to: staged)
        _ = try await session.store.replace(b.room, staged: staged, origin: nil, caller: .agent)
        await session.refreshNow()
        session.saveFront()
        try await until(10, "the conflict") { question(b)?.choices.contains { $0.id == "replace" } == true }
        try session.choose("reload")
        try await until(10, "the project's version") { session.unsaved.isEmpty }
        #expect(session.model.apart == [b.room])
        await session.close()
    }

    /// Only the window with the sheet waits.
    @Test func aSheetHoldsItsOwnWindowBack() async throws {
        let place = try await Place(); defer { place.clean() }
        let b = try await bench(place), session = b.session, reloads = b.editor.reloads
        session.setStudioSheet(true, on: .asset(b.room))
        let folder = try await session.store.stagingFolder(), staged = folder.appending(path: b.file.lastPathComponent)
        try (Data(contentsOf: b.file) + Data("\n".utf8)).write(to: staged)
        _ = try await session.store.replace(b.room, staged: staged, origin: nil, caller: .agent)
        await session.refreshNow()
        #expect(b.editor.reloads == reloads && session.model.asset(b.room)?.state == .changedOutside)
        #expect(!session.covers(.project))
        session.setStudioSheet(false, on: .asset(b.room))
        try await until(10, "the reload") { b.editor.reloads == reloads + 1 }
        await session.close()
    }

    // MARK: Questions

    @Test func eachWindowHasItsOwnQuestion() async throws {
        let place = try await Place(); defer { place.clean() }
        let b = try await bench(place), session = b.session
        session.cameToFront(.project)
        session.tell("One", "")
        session.tell("Two", "", about: b.room)
        session.tell("Three", "", about: b.room)
        #expect(session.question(on: .window)?.title == "One" && question(b)?.title == "Two")
        #expect(b.own.forward == 1)
        let two = try #require(question(b))
        session.answer(two, two.choices[0])
        #expect(question(b) == nil)
        try await until(10, "the next one") { question(b)?.title == "Three" }
        #expect(session.question(on: .window)?.title == "One")
        await session.close()
    }

    @Test func noQuestionWaitsInAWindowNobodySees() async throws {
        let place = try await Place(); defer { place.clean() }
        let b = try await bench(place), session = b.session
        // The project's window is minimized. A question about the asset doesn't wait for it, and any other goes where it is seen.
        b.main.isSeen = false
        session.tell("Mine", "", about: b.room)
        #expect(question(b)?.title == "Mine")
        try session.choose("ok")
        try await rest()
        session.tell("Everyone's", "")
        #expect(question(b)?.title == "Everyone's" && b.main.forward == 0)
        try session.choose("ok")
        try await rest()
        // The asset's window is minimized: it comes up for its own question.
        (b.own.isSeen, b.main.isSeen) = (false, true)
        session.cameToFront(.project)
        session.tell("Mine again", "", about: b.room)
        #expect(question(b)?.title == "Mine again" && b.own.forward == 1)
        // The window goes while its question waits. The question moves on.
        session.model.leaveWindow(b.room)
        try await until(10, "in the project's window") { session.question(on: .window)?.title == "Mine again" }
        await session.close()
    }

    @Test func theSystemMakesNoTabsOfWindows() {
        let before = NSWindow.allowsAutomaticWindowTabbing
        defer { NSWindow.allowsAutomaticWindowTabbing = before }
        NSWindow.allowsAutomaticWindowTabbing = true
        AppDelegate().applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification))
        #expect(!NSWindow.allowsAutomaticWindowTabbing)
    }
}
