import AppKit
import Foundation
import GTCore
import GTShell
import Testing
@testable import GTApp
@testable import StudioEditors

/// Ways in which edits could be lost, or something could run that the person did not allow.
@Suite(.serialized) @MainActor struct LostWorkTests {
    private final class Defaults: UserDefaults {
        var values: [String: Any] = [:]
        override func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
        override func set(_ value: Any?, forKey key: String) { values[key] = value }
    }
    private func ask(_ place: Place, _ command: String, _ input: JSONValue, _ caller: Caller) async throws -> CommandAnswer {
        try #require(try await OwnerClient(project: place.project).send(OwnerRequest(command: command, input: input, caller: caller), timeout: .seconds(20)))
    }

    // MARK: Permission

    @Test func aProgramCantApproveAJob() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let job = try await session.center.enqueue(JobRequest(command: "texture.train", input: [:], lane: .gpu, caller: .agent, sources: [], timeLimit: 60,
                                                              diskEstimate: 0, resultName: "Wall", resultKind: "ntex", tool: "texture")).id
        await session.refreshNow()
        func state() async throws -> JobState { try await session.center.job(job).state }
        #expect(try await state() == .waitingForApproval)

        // Any program can say that it is the command line.
        let answer = try await ask(place, "job.approve", ["job": .int(job)], .cli)
        #expect(answer.error?.code == "approval.required")
        #expect(try await state() == .waitingForApproval)
        #expect(session.questions.first?.message.contains("Wall") == true)
        try session.choose("decline")
        #expect(try await state() == .waitingForApproval)

        // Refused at once: an agent, and a job that isn't there.
        #expect(try await ask(place, "job.approve", ["job": .int(job)], .agent).error?.code == "approval.personOnly")
        #expect(try await ask(place, "job.approve", ["job": 99], .cli).error?.code == "job.notFound")
        #expect(session.questions.isEmpty)

        _ = try await ask(place, "job.approve", ["job": .int(job)], .cli)
        try session.choose("allow")
        try await until(5, "queued") { session.model.jobs.first?.state == .queued }
        session.perform(.cancelJob(job))
        try await until(10, "canceled") { session.model.jobs.first?.state == .canceled }
        await session.close()
    }

    @Test func allowMeansTheAssetInTheQuestion() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let first = try await session.importHaptic()
        #expect(try await ask(place, "asset.remove", ["asset": "Contacts"], .agent).error?.code == "approval.required")
        // Before the answer, another asset gets the name.
        #expect(await session.act("asset.rename", ["asset": .string(first), "name": "Feet"]))
        let second = try await session.importHaptic("Tuned.hapticrules")
        try session.choose("allow")
        try await until(5, "asked again") { !session.questions.isEmpty }
        #expect(await session.store.assets().count == 2)
        #expect(session.questions.first?.message.contains("Feet") == true)
        try session.choose("allow")
        try await until(5, "removed") { session.model.assets.map(\.id) == [second] }

        // Gone before the answer.
        _ = try await ask(place, "asset.remove", ["asset": "Contacts"], .agent)
        #expect(await session.act("asset.remove", ["asset": .string(second)]))
        try session.choose("allow")
        try await until(5, "told") { session.questions.first?.title.contains("Contacts") == true }
        // One that never was isn't asked about.
        try session.choose("ok")
        #expect(try await ask(place, "asset.remove", ["asset": "Contacts"], .agent).error?.code == "asset.notFound")
        #expect(session.questions.isEmpty)
        await session.close()
    }

    /// A file outside the project: the yes is for the path that was shown, and not for where it leads later.
    @Test func theQuestionAboutALinkShowsTheRealPath() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let id = try await session.importHaptic()
        let outside = place.folder.appending(path: "Outside"), link = outside.appending(path: "Nice.hapticrules")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let rules = try await session.store.asset(id), own = session.store.url(of: rules), found = try #require(realpath(outside.path, nil))
        let real = String(cString: found); free(found)
        for name in ["First", "Second"] { try FileManager.default.copyItem(at: own, to: outside.appending(path: "\(name).hapticrules")) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside.appending(path: "First.hapticrules"))
        try await session.askPermission("asset.link", ["file": .string(link.path)], .agent)
        #expect(session.questions[0].message.contains("\(real)/First.hapticrules\n") && !session.questions[0].message.contains("Nice"), "\(session.questions[0].message)")
        #expect(session.questions[0].message.contains("for agents too. Its full path is saved in project.json"))
        // Another file takes its place before the answer.
        try FileManager.default.removeItem(at: outside.appending(path: "First.hapticrules"))
        try FileManager.default.createSymbolicLink(at: outside.appending(path: "First.hapticrules"), withDestinationURL: outside.appending(path: "Second.hapticrules"))
        try session.choose("allow")
        try await until(5, "asked again") { !session.questions.isEmpty }
        #expect(session.questions[0].message.contains("\(real)/Second.hapticrules\n"), "\(session.questions[0].message)")
        #expect(await session.store.assets().count == 1)
        try session.choose("allow")
        try await until(5, "linked") { session.model.assets.count == 2 }
        let linked = try #require(await session.store.assets().first { $0.isLinked })
        #expect(linked.path == "\(real)/Second.hapticrules" && session.store.isAllowed(linked))
        await session.close()
    }

    /// Undo, redo and stopping a job, when a program wants them.
    @Test func theQuestionSaysWhichStepOrJob() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let id = try await session.importHaptic()
        await #expect(throws: CommandError.self) { try await session.askPermission("project.redo", [:], .agent) }
        try await session.askPermission("project.undo", [:], .agent)
        try await session.askPermission("project.undo", [:], .agent)
        #expect(session.questions.count == 1 && session.questions[0].message.contains("Add Contacts"))
        // One more step before the answer: undo would take back that one.
        #expect(await session.act("asset.rename", ["asset": .string(id), "name": "Feet"]))
        try session.choose("allow")
        try await until(5, "asked again") { !session.questions.isEmpty }
        #expect(session.questions[0].message.contains("Rename Contacts to Feet"))
        #expect(await session.store.assets().map(\.name) == ["Feet"])
        // The list catches up a moment later, and what follows waits for its names.
        await session.refreshNow()
        try session.choose("allow")
        try await until(5, "undone") { session.model.assets.map(\.name) == ["Contacts"] }
        try await session.askPermission("project.redo", [:], .cli)
        #expect(session.questions[0].message.contains("Rename Contacts to Feet"))
        try session.choose("allow")
        try await until(5, "redone") { session.model.assets.map(\.name) == ["Feet"] }

        let job = try await session.center.enqueue(JobRequest(command: "texture.train", input: [:], lane: .cpu, caller: .hand, sources: [], timeLimit: 60,
                                                              diskEstimate: 0, resultName: "Wall", resultKind: "ntex", tool: "texture")).id
        try await session.askPermission("job.cancel", ["job": .int(job)], .agent)
        #expect(session.questions[0].message.contains("Wall"))
        try session.choose("decline")
        #expect(try await session.center.job(job).state.isFinished == false)
        try await session.askPermission("job.cancel", ["job": .int(job)], .agent)
        try session.choose("allow")
        try await until(10, "canceled") { session.model.jobs.first?.state == .canceled }
        #expect(session.questions.isEmpty)
        await session.close()
    }

    @Test func allowAsksAboutUnsavedEdits() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let id = try await session.importHaptic()
        session.model.open(id)
        try session.edit(id, mass: 3)
        _ = try await ask(place, "asset.remove", ["asset": "Contacts"], .agent)
        try session.choose("allow")
        try await until(5, "asked about the edits") { !session.questions.isEmpty }
        try session.choose("cancel")
        #expect(await session.store.assets().count == 1)
        #expect(try session.unsaved == [id] && session.mass(id) == 3)

        // Saved after the question was asked: the asset isn't the one that was asked about any more.
        _ = try await ask(place, "asset.remove", ["asset": "Contacts"], .agent)
        #expect(await session.save(id))
        try session.choose("allow")
        try await until(5, "asked again") { !session.questions.isEmpty }
        #expect(await session.store.assets().count == 1)
        try session.edit(id, mass: 4)
        try session.choose("allow")
        try session.choose("remove")
        try await until(5, "removed") { session.model.assets.isEmpty && session.model.tabs.isEmpty }
        #expect(session.unsaved.isEmpty && session.questions.isEmpty)
        await session.close()
    }

    // MARK: Undo

    @Test func undoPastASaveAndRedoIsUnsaved() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let id = try await session.importHaptic()
        let file = try #require(session.url(ofAsset: id)), original = try Data(contentsOf: file)
        session.model.open(id)
        try session.edit(id, mass: 3)
        try await until(5, "editor step") { session.model.undoName == "Set Mass" }
        #expect(await session.save(id))
        let saved = try Data(contentsOf: file)
        await session.refreshNow()

        /// The editor's own undo, the project's, then the editor's redo: 3 on the screen, but not in the file.
        func backAndForth() async throws {
            session.undo()
            try await until(5, "only the project's step is left") { session.model.undoName == "Change Contacts" }
            session.undo()
            try await until(5, "file is back") { (try? Data(contentsOf: file)) == original }
            await session.refreshNow()
            session.redo()
            #expect(try session.mass(id) == 3)
            #expect(session.unsaved == [id])
            await session.refreshNow()
            #expect(try session.mass(id) == 3)
            #expect(session.unsaved == [id] && session.canSave)
        }
        try await backAndForth()
        // The project's redo brings both together again.
        session.redo()
        try await until(5, "file is as saved") { (try? Data(contentsOf: file)) == saved }
        await session.refreshNow()
        #expect(session.unsaved.isEmpty)
        #expect(try session.mass(id) == 3)

        try await backAndForth()
        session.model.close(id)
        #expect(session.model.tabs == [id])
        try session.choose("save")
        try await until(5, "asked which one") { !session.questions.isEmpty }
        try session.choose("replace")
        try await until(5, "saved") { session.unsaved.isEmpty }
        #expect(try Data(contentsOf: file) == saved)
        await session.close()
    }

    // MARK: The last edit

    /// A project with a material whose editor has an edit that is not a step yet.
    private func material(_ place: Place, _ state: AppState) async throws -> (session: ProjectSession, asset: ShellAsset, tab: MaterialTab) {
        final class Box { var tab: MaterialTab? }
        let box = Box()
        state.environment.catalog.registerLive(kind: "material") { let tab = MaterialTab($0); box.tab = tab; return tab }
        let session = try await state.session(at: place.project)
        try #require(await session.run("material.import", input: ["picture": .string(place.picture().path)]).ok)
        await session.refreshNow()
        let asset = try #require(session.model.assets.first)
        session.model.open(asset.id)
        _ = session.model.editor(asset)
        let tab = try #require(box.tab)
        try await until(20, "the material opens") { tab.material.phase == .ready }
        return (session, asset, tab)
    }
    private func change(_ tab: MaterialTab, _ roughness: Float) {
        var next = tab.material.recipe
        next.roughnessBase = roughness
        tab.material.edit(next)
        #expect(tab.isWaiting)
    }

    @Test func quittingWaitsForAWindowThatIsClosing() async throws {
        let place = try await Place(); defer { place.clean() }
        let state = AppState(environment: place.environment(), defaults: Defaults())
        let (session, asset, tab) = try await material(place, state)
        let manifest = try #require(session.url(ofAsset: asset.id)).appending(path: "manifest.json"), before = try Data(contentsOf: manifest)
        change(tab, 0.9)
        let closing = state.windowClosed(session)
        try await Task.sleep(for: .milliseconds(5))
        #expect(await state.prepareToQuit(save: true))
        #expect(try Data(contentsOf: manifest) != before)
        await closing.value
        #expect(state.sessions.isEmpty)
    }

    @Test func aFailedLastEditKeepsTheProjectOpen() async throws {
        let place = try await Place(); defer { place.clean() }
        let state = AppState(environment: place.environment(), defaults: Defaults())
        var shown: [URL] = []
        state.showProject = { shown.append($0) }
        let (session, asset, tab) = try await material(place, state)
        // Another program changes the material, so the command refuses.
        let note = try #require(session.url(ofAsset: asset.id)).appending(path: "note.txt")
        try Data("x".utf8).write(to: note)

        change(tab, 0.9)
        await state.windowClosed(session).value
        #expect(shown == [place.project] && state.sessions.count == 1)
        #expect(session.questions.count == 1)
        try session.choose("ok")
        #expect(try await state.session(at: place.project) === session)

        change(tab, 0.8)
        #expect(await state.prepareToQuit(save: true) == false)
        #expect(state.sessions.count == 1)
        try session.choose("ok")

        // A closed tab comes back.
        change(tab, 0.7)
        session.model.close(asset.id)
        #expect(session.model.tabs.isEmpty)
        try await until(20, "the tab is back") { session.model.tabs == [asset.id] && session.questions.count == 1 }
        try session.choose("ok")

        // Undo while the edit can't be saved takes back nothing else.
        change(tab, 0.6)
        session.undo()
        try await until(20, "refused") { !tab.isWaiting }
        try await Task.sleep(for: .milliseconds(200))
        #expect(await session.store.assets().count == 1)

        try FileManager.default.removeItem(at: note)
        change(tab, 0.5)
        #expect(await state.prepareToQuit(save: true))
        #expect(state.sessions.isEmpty)
    }

    // MARK: A copy

    @Test func aRefusedSaveOffersACopy() async throws {
        let place = try await Place(); defer { place.clean() }
        var environment = place.environment()
        let copy = place.folder.appending(path: "Kept.hapticrules")
        var places: [URL?] = [nil, copy], names: [String] = []
        environment.placeForCopy = { names.append($0); return places.removeFirst() }
        let session = try await ProjectSession.open(at: place.project, environment: environment)
        let id = try await session.importHaptic()
        session.model.open(id)
        try session.edit(id, mass: 3)
        try FileManager.default.removeItem(at: #require(session.url(ofAsset: id)))
        for _ in 0..<2 {
            #expect(await session.save(id) == false)
            try session.choose("copy")
            try await Task.sleep(for: .milliseconds(50))
        }
        try await until(5, "the copy") { places.isEmpty && FileManager.default.fileExists(atPath: copy.path) }
        #expect(names == ["Contacts.hapticrules", "Contacts.hapticrules"])
        // The edits stay in the editor too.
        #expect(try session.unsaved == [id] && session.mass(id) == 3)
        let answer = await session.run("asset.import", input: ["file": .string(copy.path)])
        try #require(answer.ok, "\(String(describing: answer.error))")
        await session.refreshNow()
        #expect(try session.mass(#require(session.model.assets.first { $0.name == "Kept" }?.id)) == 3)
        await session.close()
    }

    @Test func aRemovedAssetKeepsItsTabAndEdits() async throws {
        let place = try await Place(); defer { place.clean() }
        var environment = place.environment()
        let copy = place.folder.appending(path: "Kept.hapticrules")
        environment.placeForCopy = { _ in copy }
        let session = try await ProjectSession.open(at: place.project, environment: environment)
        let id = try await session.importHaptic()
        session.model.open(id)
        try session.edit(id, mass: 3)
        // The form for this command doesn't ask.
        #expect(await session.act("asset.remove", ["asset": .string(id)]))
        await session.refreshNow()
        #expect(session.model.tabs == [id] && session.model.active == id)
        #expect(session.model.asset(id)?.name == "Contacts" && session.model.asset(id)?.state == .missing)
        #expect(try session.mass(id) == 3)

        // Undo of the removal: everything goes on as before.
        #expect(await session.act("project.undo"))
        await session.refreshNow()
        #expect(session.model.asset(id)?.state == .current && session.unsaved == [id])
        #expect(await session.save(id))

        try session.edit(id, mass: 4)
        #expect(await session.act("asset.remove", ["asset": .string(id)]))
        await session.refreshNow()
        session.model.close(id)
        try session.choose("save")
        try await until(5, "refused") { !session.questions.isEmpty }
        #expect(session.questions.first?.title.contains("Contacts") == true)
        try session.choose("copy")
        try await until(5, "the copy is all there is to keep") { session.model.tabs.isEmpty }
        #expect(session.unsaved.isEmpty && session.model.assets.isEmpty && session.questions.isEmpty)
        #expect(FileManager.default.fileExists(atPath: copy.path))
        await session.close()
    }

    // MARK: One window for each folder

    @Test func oneFolderHasOneSpelling() async throws {
        let place = try await Place(); defer { place.clean() }
        let real = place.project.path(percentEncoded: false)
        #expect(real.hasPrefix("/private/") && real.hasSuffix("/Courtyard/"))
        let short = String(real.dropFirst("/private".count)), noSlash = String(short.dropLast())
        let link = place.folder.appending(path: "Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: place.project)
        for path in [real, short, noSlash, link.path, noSlash + "/../Courtyard"] {
            #expect(AppState.address(URL(filePath: path)) == place.project, "\(path)")
            #expect(AppState.address(URL(filePath: path, directoryHint: .notDirectory)) == place.project, "\(path)")
        }
        // A folder that isn't there.
        #expect(AppState.address(URL(filePath: noSlash + "/No/Where")).path(percentEncoded: false) == real + "No/Where/")

        let defaults = Defaults()
        defaults.values["recentProjects"] = [short, real, noSlash]
        let state = AppState(environment: place.environment(), defaults: defaults)
        #expect(state.recents == [real])
        await state.windowClosed(try await state.session(at: URL(filePath: noSlash))).value
        #expect(state.recents == [real])
    }

    /// macOS gives a restored window the value that it had, perhaps from an older version of the app.
    @Test func restoredWindowsNeverDouble() async throws {
        let place = try await Place(); defer { place.clean() }
        let state = AppState(environment: place.environment(), defaults: Defaults())
        let short = String(place.project.path(percentEncoded: false).dropFirst("/private".count)), noSlash = String(short.dropLast())
        let first = UUID(), second = UUID(), third = UUID()
        #expect(state.windowOpened(first, at: URL(filePath: short)) == .here(place.project))
        #expect(state.windowOpened(second, at: URL(filePath: noSlash, directoryHint: .notDirectory)) == .elsewhere(place.project))
        #expect(state.windowOpened(third, at: place.project) == .elsewhere(place.project))
        #expect(state.windowOpened(first, at: place.project) == .here(place.project))   // Try Again
        state.windowGone(second)
        #expect(state.hasWindows)
        state.windowGone(first)
        #expect(state.windowOpened(third, at: place.project) == .here(place.project))
        state.windowGone(third)
        #expect(state.windowOpened(first, at: place.folder.appending(path: "Gone")) == .gone)
        #expect(state.windowOpened(first, at: nil) == .gone)
        #expect(!state.hasWindows)
    }

    /// Asking SwiftUI again for a folder that has a window made two windows open and close each other without end.
    @Test func aFolderWithAWindowIsNotOpenedAgain() async throws {
        let place = try await Place(); defer { place.clean() }
        let state = AppState(environment: place.environment(), defaults: Defaults())
        var shown: [URL] = []
        // Both at once after a crash: macOS restores the window, and the Finder asks for the folder.
        state.openFromOutside([place.project])
        let first = UUID(), second = UUID()
        #expect(state.windowOpened(first, at: place.project) == .here(place.project))
        state.showProject = { shown.append($0) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(state.windowOpened(second, at: place.project) == .elsewhere(place.project))
        state.show(place.project)
        #expect(shown == [])
        // Its window comes forward.
        var window: NSWindow? = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 100, height: 100), styleMask: [], backing: .buffered, defer: true)
        window?.isReleasedWhenClosed = false
        state.window(first, is: try #require(window))
        state.show(place.project)
        #expect(shown == [] && window?.isVisible == true)
        window?.close(); window = nil
        // Once it is closed, the folder opens as usual.
        state.windowGone(first)
        state.show(place.project)
        #expect(shown == [place.project])
    }
}
