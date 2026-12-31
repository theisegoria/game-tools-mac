import Foundation
import GTCore
import GTShell
import Testing
@testable import ClothEditor
@testable import GTApp
@testable import HapticEditor

/// Edits, imports and questions while something else is going on: a save, a refresh, an open sheet, quitting.
@Suite(.serialized) @MainActor struct EditSafetyTests {
    private final class Defaults: UserDefaults {
        var values: [String: Any] = [:]
        override func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
        override func set(_ value: Any?, forKey key: String) { values[key] = value }
    }
    /// Another light project, for an edit that every command can read.
    private static let edited: Data = {
        let url = examples.appending(path: "../../Neural Light Studio/Examples/Screen.nlightproject").standardizedFileURL
        return (try? Data(contentsOf: url)) ?? Data()
    }()
    private func light(_ place: Place, copy: URL? = nil) async throws -> (session: ProjectSession, id: String, editor: TestEditor, file: URL) {
        var environment = place.environment()
        environment.catalog.registerFile(kind: "light") { try TestEditor($0) }
        environment.placeForCopy = { _ in copy }
        let session = try await ProjectSession.open(at: place.project, environment: environment)
        try #require(await session.run("light.create", input: ["name": "Room"]).ok)
        await session.refreshNow()
        let id = try #require(session.model.assets.first?.id)
        session.model.open(id)
        let editor = try #require(try session.openEditor(id)?.editor as? TestEditor)
        try #require(Self.edited != editor.data && !Self.edited.isEmpty)
        return (session, id, editor, try #require(session.url(ofAsset: id)))
    }
    private func document(_ session: ProjectSession, _ id: String) throws -> AnyObject? {
        try (session.openEditor(id)?.editor as? StudioFileEditor<HapticEditorHost>)?.host.model.document
    }
    /// Lets the main actor's other work run, when nothing is expected to change.
    private func rest(_ milliseconds: Int = 150) async throws { try await pause(.milliseconds(milliseconds)) }

    // MARK: Copies and conflicts

    @Test(arguments: [false, true]) func aCopyOfAClothIsAClothProject(overAnOlderOne: Bool) async throws {
        let place = try await Place(); defer { place.clean() }
        var environment = place.environment()
        let copy = place.folder.appending(path: "Kept.nclothproject", directoryHint: .isDirectory)
        environment.placeForCopy = { _ in copy }
        if overAnOlderOne {
            try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: copy.appending(path: "old.txt"))
        }
        let session = try await ProjectSession.open(at: place.project, environment: environment)
        try #require(await session.run("cloth.create", input: ["name": "Sleeve"]).ok)
        await session.refreshNow()
        let id = try #require(session.model.assets.first?.id)
        session.model.open(id)
        let editor = try #require(try session.openEditor(id)?.editor as? StudioFileEditor<ClothEditorHost>)
        let studio = try #require(editor.host.model.studio), wanted = studio.documents[0].project.material.arealDensity * 2
        studio.documents[0].project.material.arealDensity = wanted
        try await until(10, "unsaved") { session.unsaved == [id] }
        #expect(await session.act("asset.remove", ["asset": .string(id)]))
        await session.refreshNow()
        #expect(await session.save(id) == false)
        try session.choose("copy")
        try await until(10, "the copy is all there is to keep") { session.model.tabs.isEmpty || !session.questions.isEmpty }
        #expect(session.questions.isEmpty, "\(session.questions.map(\.message))")
        #expect(try ClothFolder(copy).project.material.arealDensity == wanted)
        #expect(!FileManager.default.fileExists(atPath: copy.appending(path: "old.txt").path))
        #expect(await session.act("asset.import", ["file": .string(copy.path)]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.folder.path).filter { $0.contains("Kept") } == ["Kept.nclothproject"])
        await session.close()
    }

    @Test func aConflictSaysWhatIsLostAndOffersACopy() async throws {
        let place = try await Place(); defer { place.clean() }
        let copy = place.folder.appending(path: "Kept.nlightproject")
        let (session, id, editor, file) = try await light(place, copy: copy)
        editor.data = Self.edited
        let other = place.folder.appending(path: "Other.nlightproject")
        try (Data(contentsOf: file) + Data("\n".utf8)).write(to: other)
        let folder = try await session.store.stagingFolder(), staged = folder.appending(path: file.lastPathComponent)
        try FileManager.default.copyItem(at: other, to: staged)
        _ = try await session.store.replace(id, staged: staged, origin: nil, caller: .agent)
        await session.refreshNow()

        #expect(await session.save(id) == false)
        let question = try #require(session.questions.first)
        #expect(question.choices.first { $0.id == "reload" }?.kind == .destructive)
        #expect(question.choices.first { $0.id == "replace" }?.kind == .normal)
        try session.choose("copy")
        try await until(10, "asked again") { !session.questions.isEmpty }
        #expect(try Data(contentsOf: copy) == Self.edited)
        #expect(session.unsaved == [id] && editor.data == Self.edited && session.questions.first?.choices.contains { $0.id == "copy" } == true)
        try session.choose("replace")
        try await until(10, "saved") { session.unsaved.isEmpty }
        #expect(try Data(contentsOf: file) == Self.edited)
        // What the question says: the other version is one step back.
        #expect(await session.act("project.undo"))
        #expect(try Data(contentsOf: file) == Data(contentsOf: other))
        await session.close()
    }

    // MARK: A sheet of a studio's editor

    @Test func anOpenSheetHoldsAReloadBack() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let id = try await session.importHaptic()
        session.model.open(id)
        let before = try #require(try document(session, id))
        session.hasStudioSheet = true
        #expect(await session.run("haptic.set", input: ["rules": .string(id), "setting": "gain", "value": "0.25"], caller: .agent).ok)
        await session.refreshNow()
        #expect(try document(session, id) === before)
        #expect(session.model.asset(id)?.state == .changedOutside)
        // Nothing that changes what is in front.
        #expect(session.isCovered)
        session.closeFront()
        #expect(session.model.tabs == [id])

        var order: [String] = []
        session.afterSheet { order.append("after") }
        #expect(order.isEmpty)
        session.hasStudioSheet = false
        #expect(order == ["after"])
        session.afterSheet { order.append("now") }
        #expect(order == ["after", "now"])
        try await until(10, "reloaded") { session.model.asset(id)?.state == .current }
        #expect(try document(session, id) !== before)

        // Removed meanwhile: the tab goes with the sheet.
        session.hasStudioSheet = true
        #expect(await session.act("asset.remove", ["asset": .string(id)]))
        await session.refreshNow()
        #expect(session.model.tabs == [id])
        session.hasStudioSheet = false
        try await until(10, "closed") { session.model.tabs.isEmpty }
        await session.close()
    }

    // MARK: Saving

    /// Starts a save and stops it while it writes.
    private func startSaving(_ session: ProjectSession, _ id: String, _ editor: TestEditor) async throws -> Task<Bool, Never> {
        editor.door.isClosed = true
        let save = Task { await session.save(id) }
        try await until(10, "writing") { editor.door.waiting == 1 }
        return save
    }

    @Test func anEditMadeWhileSavingStaysUnsaved() async throws {
        let place = try await Place(); defer { place.clean() }
        let (session, id, editor, file) = try await light(place)
        editor.data = Self.edited
        let save = try await startSaving(session, id, editor)
        let later = Self.edited + Data("\n".utf8)
        editor.data = later
        editor.door.isClosed = false
        #expect(await save.value)
        #expect(try Data(contentsOf: file) == Self.edited)
        #expect(session.unsaved == [id])
        await session.refreshNow()
        #expect(editor.data == later && editor.reloads == 0)
        #expect(await session.save(id))
        #expect(try Data(contentsOf: file) == later && session.unsaved.isEmpty)
        await session.close()
    }

    @Test func aSecondSaveWaitsForTheFirstAndSavesTheRest() async throws {
        let place = try await Place(); defer { place.clean() }
        let (session, id, editor, file) = try await light(place)
        editor.data = Self.edited
        let first = try await startSaving(session, id, editor)
        let later = Self.edited + Data("\n".utf8)
        editor.data = later
        let all = Task { await session.saveAll() }
        try await rest()
        editor.door.isClosed = false
        #expect(await first.value)
        #expect(await all.value)
        #expect(try Data(contentsOf: file) == later && session.unsaved.isEmpty && session.questions.isEmpty)
        await session.close()
    }

    /// Don't Save, while an earlier Save is still writing.
    @Test func discardedEditsAreNotSavedAfterAll() async throws {
        let place = try await Place(); defer { place.clean() }
        let (session, id, editor, file) = try await light(place)
        let before = try Data(contentsOf: file)
        editor.data = Self.edited
        let save = try await startSaving(session, id, editor)
        session.discardAll()
        editor.door.isClosed = false
        #expect(await save.value)
        #expect(try Data(contentsOf: file) == before)
        #expect(session.unsaved.isEmpty && session.questions.isEmpty)

        // The same while it waits for its turn.
        session.model.open(id)
        let second = try #require(try session.openEditor(id)?.editor as? TestEditor)
        second.data = Self.edited
        await session.gate.enter()
        let waiting = Task { await session.save(id) }
        try await rest()
        session.discard(id)
        session.gate.leave()
        #expect(await waiting.value)
        #expect(try Data(contentsOf: file) == before && session.questions.isEmpty)
        await session.close()
    }

    @Test func savingLeavesNoFolderBehind() async throws {
        let place = try await Place(); defer { place.clean() }
        let (session, id, editor, file) = try await light(place)
        let staging = place.project.appending(path: ".gametools/staging")
        func left() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? [] }
        let before = left()
        editor.data = Self.edited
        #expect(await session.save(id))
        #expect(left() == before)
        editor.data = Self.edited + Data("\n".utf8)
        try Data("other".utf8).write(to: file)
        #expect(await session.save(id) == false)
        #expect(left() == before)
        await session.close()
    }

    /// Opening trusts the hash that the last refresh compared. The store still notices a change that came after it.
    @Test func aChangeJustBeforeOpeningIsNotSavedOver() async throws {
        let place = try await Place(); defer { place.clean() }
        let (session, id, _, file) = try await light(place)
        session.discard(id)
        let other = try Data(contentsOf: file) + Data("\n".utf8)
        try other.write(to: file)
        let editor = try #require(try session.openEditor(id)?.editor as? TestEditor)
        #expect(editor.data == other)
        editor.data = Self.edited
        #expect(await session.save(id) == false)
        #expect(try Data(contentsOf: file) == other && editor.data == Self.edited && session.unsaved == [id])
        await session.close()
    }

    // MARK: Refreshing

    @Test func anOldListDoesNotTouchANewerEditor() async throws {
        let place = try await Place(); defer { place.clean() }
        let (session, id, editor, _) = try await light(place)
        // Read before the save, shown after it.
        let old = await session.look()
        editor.data = Self.edited
        #expect(await session.save(id))
        session.take(old)
        #expect(editor.reloads == 0 && session.unsaved.isEmpty)
        editor.data = Self.edited + Data("\n".utf8)
        session.take(old)
        #expect(session.unsaved == [id])
        #expect(await session.save(id))
        #expect(session.questions.isEmpty && session.unsaved.isEmpty)
        await session.refreshNow()
        #expect(editor.reloads == 0 && session.model.asset(id)?.state == .current)
        await session.close()
    }

    @Test func reloadAsksAgainAboutEditsMadeMeanwhile() async throws {
        let place = try await Place(); defer { place.clean() }
        let (session, id, editor, file) = try await light(place)
        editor.data = Self.edited
        let other = try Data(contentsOf: file) + Data("\n".utf8)
        try other.write(to: file)
        await session.refreshNow()
        session.perform(.acceptChange(id))
        await session.gate.enter()
        try session.choose("reload")
        try await rest()
        let later = Self.edited + Data("\n".utf8)
        editor.data = later
        session.gate.leave()
        try await until(10, "asked again or gone") { !session.questions.isEmpty || editor.data != later }
        #expect(editor.data == later && editor.reloads == 0)
        try session.choose("reload")
        #expect(editor.data == other && session.unsaved.isEmpty)
        await session.close()
    }

    // MARK: Commands on edited assets

    @Test func aFormSavesTheEditsItsCommandReads() async throws {
        let place = try await Place(); defer { place.clean() }
        let (session, id, editor, file) = try await light(place)
        editor.data = Self.edited
        session.openForm("light.bake")
        let form = try #require(session.form)
        form.text["name"] = "Room bake"
        #expect(form.text["light"] == id)
        await form.check()
        #expect(session.unsaved == [id])   // Check changes nothing
        await form.run()
        #expect(form.problem == nil && session.unsaved.isEmpty)
        await session.refreshNow()
        let job = try #require(session.model.jobs.first)
        #expect(job.request.sources.first?.sha256 == (try FileHash.sha256(of: file)))
        #expect(try Data(contentsOf: file) == Self.edited)
        session.perform(.cancelJob(job.id))
        try await until(10, "canceled") { session.model.jobs.first?.state == .canceled }

        // When they can't be saved, nothing starts.
        session.form = nil
        editor.data = Self.edited + Data("\n".utf8)
        try Data("other".utf8).write(to: file)
        session.openForm("light.bake")
        session.form?.text["name"] = "Room bake 2"
        #expect(await session.form?.run() == false)
        #expect(session.form?.problem != nil && session.model.jobs.count == 1)
        #expect(session.question(on: .sheet) != nil && session.question(on: .window) == nil)
        await session.close()
    }

    @Test func rebuildStartsFromTheBeginning() async throws {
        let place = try await Place(); defer { place.clean() }
        let (session, id, editor, file) = try await light(place)
        func add(_ name: String, _ command: String, _ settings: JSONValue, _ role: String, _ kind: String = "light") async throws -> String {
            let staged = try await session.store.stagingFolder().appending(path: "\(name).nlightproject")
            try FileManager.default.copyItem(at: file, to: staged)
            let source = try #require(await session.store.assets().first { $0.id == id })
            return try await session.store.add(staged: staged, name: name, kind: kind, tool: "light", origin:
                Origin(command: command, settings: settings, sources: [AssetSource(asset: id, sha256: source.sha256, role: role)]), caller: .hand).id
        }
        // As a job records it: the source by its role, and the run it went on from.
        let made = try await add("Made", "motion.train", ["resume": 3], "motion")
        await session.refreshNow()
        editor.data = Self.edited
        await session.rebuild(made)
        // The command got the asset. Only its kind is wrong in this test.
        let question = try #require(session.questions.first)
        #expect(!question.message.contains("resume") && question.title != String(localized: "This can't be rebuilt"), "\(question.title) \(question.message)")
        #expect(session.unsaved.isEmpty)
        try session.choose("ok")

        let changed = try await add("Changed", "cloth.set", ["setting": "density", "value": "1"], "from")
        await session.refreshNow()
        await session.rebuild(changed)
        #expect(session.questions.last?.title == String(localized: "This can't be rebuilt"))
        await session.close()
    }

    // MARK: Quitting

    @Test func quittingWaitsForImportsAndCommands() async throws {
        let place = try await Place(); defer { place.clean() }
        let state = AppState(environment: place.environment(), defaults: Defaults())
        let session = try await state.session(at: place.project)
        await session.gate.enter()
        session.importFiles([examples.appending(path: "Sample.hapticrules"), examples.appending(path: "Tuned.hapticrules")])
        let command = Task { await session.run("haptic.create", input: ["name": "Steps"]) }
        try await rest()
        let quit = Task { await state.prepareToQuit(save: true) }
        try await rest()
        session.gate.leave()
        #expect(await quit.value)
        #expect(await command.value.ok)
        let again = try await place.open()
        #expect(Set(again.model.assets.map(\.name)) == ["Sample", "Tuned", "Steps"])
        await again.close()
    }

    @Test func aFailedImportKeepsTheProjectOpen() async throws {
        let place = try await Place(); defer { place.clean() }
        let state = AppState(environment: place.environment(), defaults: Defaults())
        let session = try await state.session(at: place.project)
        session.importFiles([place.folder.appending(path: "Gone.hapticrules")])
        #expect(await state.prepareToQuit(save: true) == false)
        #expect(state.sessions.count == 1 && session.questions.count == 1)
        try session.choose("ok")
        #expect(await state.prepareToQuit(save: true))
    }

    // MARK: Questions and forms

    @Test func questionsComeOneAfterAnother() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        func question(_ title: String) -> Question { Question(title: title, message: "", choices: [.init("ok", "OK")]) }
        session.ask(question("One"))
        session.ask(question("Two"))
        #expect(session.shown?.title == "One" && session.question(on: .window)?.title == "One" && session.question(on: .sheet) == nil)
        try session.choose("ok")
        // The alert goes first. SwiftUI would keep the old text otherwise.
        #expect(session.shown == nil && session.questions.count == 1)
        try await until(5, "the next one") { session.shown?.title == "Two" }

        // A form is open: over the form.
        session.openForm("haptic.create")
        #expect(session.question(on: .sheet)?.title == "Two" && session.question(on: .window) == nil)
        session.form = nil
        #expect(session.question(on: .window)?.title == "Two")
        // A studio's sheet: right after it.
        session.hasStudioSheet = true
        #expect(session.question(on: .window) == nil && session.question(on: .sheet) == nil && session.shown != nil)
        session.hasStudioSheet = false
        #expect(session.question(on: .window)?.title == "Two")
        // One that comes while the last one goes.
        try session.choose("ok")
        session.ask(question("Three"))
        #expect(session.shown == nil)
        try await until(5, "the last one") { session.shown?.title == "Three" }
        try session.choose("ok")
        try await rest()
        #expect(session.shown == nil && !session.isCovered)
        await session.close()
    }

    @Test func nothingBehindAFormChanges() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let id = try await session.importHaptic()
        session.model.open(id)
        session.openForm("haptic.create")
        session.form?.text["name"] = "Steps"
        session.perform(.export)
        #expect(session.form?.command.name == "haptic.create" && session.form?.text["name"] == "Steps")
        session.closeFront()
        #expect(session.model.tabs == [id])
        session.undo()
        try await rest()
        #expect(await session.store.assets().count == 1)
        session.form = nil
        session.closeFront()
        #expect(session.model.tabs.isEmpty)
        await session.close()
    }

    @Test func undoInATextFieldLeavesTheProjectAlone() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let id = try await session.importHaptic()
        session.undo(typing: true)
        session.model.open(id)
        session.undo(typing: true)
        try await rest()
        #expect(await session.store.assets().map(\.id) == [id])
        // What the editor in front did can be undone from its fields.
        try session.edit(id, mass: 3)
        try await until(5, "a step") { session.model.undoName == "Set Mass" }
        session.undo(typing: true)
        #expect(try session.mass(id) != 3)
        session.undo()
        try await until(5, "the import") { session.model.assets.isEmpty }
        session.redo(typing: true)
        try await rest()
        #expect(session.model.assets.isEmpty)
        await session.close()
    }

    // MARK: Jobs and folders

    @Test func aLongWriteDoesNotStopTheJobList() async throws {
        let place = try await Place(); defer { place.clean() }
        let made = examples.appending(path: "Sample.hapticrules").path
        let script = "#!/bin/sh\nwhile [ ! -e \"$2/go\" ]; do [ -e \"$0\" ] || exit 0; sleep 0.05; done\nmkdir -p \"$2/output\"\ncp '\(made)' \"$2/output/Made.hapticrules\"\nprintf '{\"file\":\"Made.hapticrules\",\"result\":{}}' > \"$2/result.json\"\n"
        try script.write(to: place.idleWorker, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: place.idleWorker.path)
        let session = try await place.open()
        func request(_ name: String, _ caller: Caller) -> JobRequest {
            // An agent's long run on the GPU waits for a person.
            JobRequest(command: "haptic.create", input: [:], lane: caller == .hand ? .cpu : .gpu, caller: caller, sources: [], timeLimit: 36000, diskEstimate: 0, resultName: name, resultKind: "haptic", tool: "haptic")
        }
        let job = try await session.center.enqueue(request("Made", .hand)).id
        // A long export.
        await session.gate.enter()
        try Data().write(to: place.project.appending(path: ".gametools/jobs/\(job)/go"))
        try await until(20, "done in the list") { session.needsRefresh(.all); return session.model.jobs.first { $0.id == job }?.state == .done }
        let waiting = try await session.center.enqueue(request("Asked", .agent)).id
        try await until(10, "the notice") { session.needsRefresh(.all); return place.asked == [waiting] }
        #expect(session.model.assets.isEmpty)
        session.gate.leave()
        try await until(10, "the result") { session.model.assets.map(\.name) == ["Made"] }
        await session.close()
    }

    @Test func aMovedProjectOpensAtItsNewPlace() async throws {
        let place = try await Place(); defer { place.clean() }
        let state = AppState(environment: place.environment(), defaults: Defaults(), patience: .milliseconds(1500))
        let old = try await state.session(at: place.project)
        let id = try await old.importHaptic()
        old.model.open(id)
        _ = try old.openEditor(id)
        var hidden: [URL] = []
        state.hideProject = { hidden.append($0); state.windowClosed(old) }
        let new = AppState.address(place.folder.appending(path: "Garden"))
        try FileManager.default.moveItem(at: place.project, to: new)
        // With unsaved edits the old window stays, and the message says that it is open.
        try old.edit(id, mass: 3)
        await #expect(throws: CommandError.self) { try await state.session(at: new) }
        #expect(hidden.isEmpty)
        old.discardAll()
        let session = try await state.session(at: new)
        #expect(hidden.count == 1 && session !== old && session.root == new && session.model.assets.map(\.id) == [id])
        #expect(state.recents == [new.path(percentEncoded: false)] && state.sessions.count == 1)
        #expect(await state.prepareToQuit(save: true))
    }
}
