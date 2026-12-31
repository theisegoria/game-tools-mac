import FaceEditor
import Foundation
import GTCore
import GTShell
import LightEditor
import MotionEditor
import SkinEditor
import SwiftUI
import Testing
import VoxelEditor
@testable import GTApp
@testable import HapticEditor
@testable import TerrainEditor

@Suite(.serialized) @MainActor struct SessionTests {
    @Test func outsideCommandShowsAndUndoReverts() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let client = try OwnerClient(project: place.project)
        let request = OwnerRequest(command: "haptic.create", input: ["name": "Steps"], caller: .agent)
        let answer = try #require(try await client.send(request, timeout: .seconds(20)))
        #expect(answer.ok)
        try await until(5, "asset appears") { session.model.assets.map(\.name) == ["Steps"] }
        #expect(session.model.events.first?.caller == .agent)
        #expect(session.model.events.first?.command == "haptic.create")
        #expect(session.model.undoName == "Add Steps (agent)")
        // Read at low priority, so a busy Mac takes a while.
        try await until(20, "facts") { session.model.assets.first?.facts.isEmpty == false }

        session.undo()
        try await until(5, "undo") { session.model.assets.isEmpty && session.model.redoName == "Add Steps (agent)" }
        #expect(session.model.undoName == nil)
        session.redo()
        try await until(5, "redo") { session.model.assets.count == 1 }
        #expect(session.questions.isEmpty)
        await session.close()
        // The lock is free again.
        await (try ProjectStore.open(at: place.project)).close()
    }

    /// A project from elsewhere names a file of this person. The window says so and reads it only after a yes.
    @Test func aLinkThatCameWithTheProjectAsksFirst() async throws {
        let place = try await Place(); defer { place.clean() }
        var session = try await place.open()
        #expect(await session.run("haptic.create", input: ["name": "Steps"]).ok)
        await session.close()

        let manifest = place.project.appending(path: "project.json"), folder = AppState.address(place.folder)
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        var assets = try #require(json["assets"] as? [[String: Any]])
        let id = try #require(assets.first?["id"] as? String), path = try #require(assets.first?["path"] as? String)
        let outside = folder.appending(path: (path as NSString).lastPathComponent)
        try FileManager.default.moveItem(at: place.project.appending(path: path), to: outside)
        assets[0]["path"] = outside.path
        assets[0]["linked"] = true
        json["assets"] = assets
        try JSONSerialization.data(withJSONObject: json).write(to: manifest)

        session = try await place.open()
        try await until(5, "the link") { session.model.assets.count == 1 }
        let link = try #require(session.model.assets[0].link)
        #expect(!link.isAllowed && session.model.assets[0].facts.isEmpty)
        session.perform(.allowLink(id))
        #expect(session.questions.count == 1 && session.questions[0].message.contains(outside.path))
        try session.choose("allow")
        try await until(5, "allowed") { session.model.assets[0].link?.isAllowed == true && session.model.assets[0].state == .current }
        try await until(20, "facts") { !session.model.assets[0].facts.isEmpty }
        await session.close()
    }

    @Test func theRealCommandLineReachesTheWindow() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let made = try await launch(helper, ["haptic", "create", "Steps", "--project", place.project.path, "--json"])
        #expect(made.code == 0, "\(made.out)")
        try await until(5, "asset appears") { session.model.assets.count == 1 }
        #expect(session.model.events.first?.caller == .cli)
        #expect(session.model.undoName == "Add Steps (command line)")
        // Removing needs a person.
        let removed = try await launch(helper, ["asset", "remove", "Steps", "--project", place.project.path])
        #expect(removed.code == 1)
        try await until(5, "refusal in the log") { session.model.events.first?.failed == true }
        #expect(session.model.assets.count == 1)
        // The window asks. After a no nothing happens, after a yes it is the person's own step.
        #expect(session.questions.count == 1 && session.questions[0].message.contains("Steps"))
        try session.choose("decline")
        #expect(session.model.assets.count == 1)
        _ = try await launch(helper, ["asset", "remove", "Steps", "--project", place.project.path])
        try session.choose("allow")
        try await until(5, "removed") { session.model.assets.isEmpty }
        #expect(session.model.undoName == "Remove Steps")
        await session.close()
    }

    @Test func approveThenCancelWithoutTraining() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        session.importFiles([try place.picture()])
        try await until(60, "material") { session.model.assets.first?.kind == "material" }
        try await until(20, "picture") { session.model.assets.first?.picture != nil }
        // The material editor gives the window its settings, and Neural Texture as something to make.
        let material = try #require(session.model.assets.first)
        session.model.open(material.id)
        #expect(session.model.editor(material) != nil && session.model.settings(material) != nil)
        let texture = try #require(session.model.makers(material).first)
        #expect(texture.id == "texture" && session.model.maker(material, texture) != nil)

        let client = try OwnerClient(project: place.project)
        func ask(_ name: String) async throws -> Int {
            let request = OwnerRequest(command: "texture.train", input: ["material": "Brick", "name": .string(name), "length": "preview", "maxSize": 64], caller: .agent)
            let answer = try #require(try await client.send(request, timeout: .seconds(20)))
            return try #require(answer.job, "\(String(describing: answer.error))")
        }
        func state(_ id: Int) -> JobState? { session.model.jobs.first { $0.id == id }?.state }

        let first = try await ask("One")
        try await until(5, "waiting") { state(first) == .waitingForApproval }
        #expect(place.asked == [first])
        #expect(session.runningJobs == 0)

        // An agent cannot approve its own job.
        let own = try #require(try await client.send(OwnerRequest(command: "job.approve", input: ["job": .int(first)], caller: .agent), timeout: .seconds(20)))
        #expect(own.error?.code == "approval.personOnly")

        session.perform(.approve(first))
        try await until(5, "queued") { state(first) == .queued }
        #expect(session.runningJobs == 1)
        session.perform(.cancelJob(first))
        try await until(10, "canceled") { state(first) == .canceled }

        // Declining.
        let second = try await ask("Two")
        try await until(5, "waiting") { state(second) == .waitingForApproval }
        session.perform(.cancelJob(second))
        try await until(10, "declined") { state(second) == .canceled }

        // Allowed for this session: the next one starts without asking.
        let third = try await ask("Three")
        try await until(5, "waiting") { state(third) == .waitingForApproval }
        session.perform(.allowSession(third))
        try await until(5, "queued") { state(third) == .queued }
        let fourth = try await ask("Four")
        try await until(5, "queued without asking") { state(fourth) == .queued }
        #expect(place.asked == [first, second, third])
        for id in [third, fourth] { session.perform(.cancelJob(id)) }
        try await until(10, "canceled") { state(third) == .canceled && state(fourth) == .canceled }
        #expect(session.model.assets.map(\.kind) == ["material"])
        #expect(session.questions.isEmpty)
        await session.close()
    }

    @Test func aHundredOutsideChanges() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let id = try await session.importHaptic()
        session.model.open(id)
        try session.edit(id, mass: 3)
        try await until(5, "unsaved") { session.unsaved == [id] }
        let file = try #require(session.url(ofAsset: id))
        let other = examples.appending(path: "Tuned.hapticrules")

        // The main thread must keep answering all the time.
        let beat = Task {
            var last = ContinuousClock.now, longest = Duration.zero
            while !Task.isCancelled {
                try? await pause(.milliseconds(5))
                longest = max(longest, .now - last); last = .now
            }
            return longest
        }
        let refreshes = session.assetRefreshes
        let script = "for i in $(seq 50); do cp \"$1\" \"$3\"; cp \"$2\" \"$3\"; done"
        let result = try await launch(URL(filePath: "/bin/sh"), ["-c", script, "sh", examples.appending(path: "States.hapticrules").path, other.path, file.path])
        #expect(result.code == 0, "\(result.out)")
        try await until(10, "noticed") { session.model.asset(id)?.state == .changedOutside }
        try await pause(.seconds(1))
        beat.cancel()
        let longest = await beat.value
        #expect(longest < .milliseconds(500), "main thread was busy for \(longest)")
        #expect(session.assetRefreshes - refreshes < 40)

        // Saving refuses, and both versions are still there.
        let outside = try Data(contentsOf: other)
        #expect(await session.save(id) == false)
        #expect(try Data(contentsOf: file) == outside)
        #expect(session.unsaved == [id])
        #expect(try session.mass(id) == 3)
        try session.choose("ok")

        // Reload asks first, because there are edits.
        session.perform(.acceptChange(id))
        try session.choose("cancel")
        #expect(try session.mass(id) == 3)
        session.perform(.acceptChange(id))
        try session.choose("reload")
        try await until(5, "reloaded") { session.model.asset(id)?.state == .current && session.unsaved.isEmpty }
        #expect(try session.mass(id) != 3)
        #expect(try Data(contentsOf: file) == outside)
        #expect(session.model.undoName == "Accept changes to Contacts")
        await session.close()
    }

    @Test func hapticEditSaveUndoAndReopen() async throws {
        let place = try await Place(); defer { place.clean() }
        var session = try await place.open()
        let id = try await session.importHaptic()
        let file = try #require(session.url(ofAsset: id))
        let original = try Data(contentsOf: file)
        #expect(try original == Data(contentsOf: examples.appending(path: "Sample.hapticrules")))
        session.model.open(id)
        let start = try session.mass(id)
        #expect(session.model.undoName == "Add Contacts")
        try session.edit(id, mass: 3)
        // The editor's own step comes first.
        try await until(5, "editor step") { session.model.undoName == "Set Mass" }
        #expect(session.canSave)
        #expect(try Data(contentsOf: file) == original)
        session.undo()
        try await until(5, "undone") { session.model.redoName == "Set Mass" }
        #expect(try session.mass(id) == start)
        session.redo()
        #expect(try session.mass(id) == 3)
        #expect(await session.save(id))
        #expect(session.unsaved.isEmpty)
        #expect(try Data(contentsOf: file) != original)
        await session.close()

        session = try await place.open()
        session.model.open(id)
        #expect(try session.mass(id) == 3)
        // The save is one step of the project, and a clean editor follows it back.
        #expect(session.model.undoName == "Change Contacts")
        session.undo()
        try await until(5, "file is back") { (try? Data(contentsOf: file)) == original }
        try await until(5, "editor follows") { (try? session.mass(id)) == start }
        #expect(session.unsaved.isEmpty)
        await session.close()
    }

    /// Terrain's editor works through the same wrapper, and leaves Haptic Composer's alone.
    @Test func terrainEditSaveUndoAndReopen() async throws {
        let place = try await Place(); defer { place.clean() }
        var session = try await place.open()
        let haptic = try await session.importHaptic()
        let sample = examples.appending(path: "../../Terrain Studio/Examples/Sample.terrainproject").standardizedFileURL
        #expect(ProjectSession.importCommand(for: sample, registry: AppState.registry).0 == "asset.import")
        let added = await session.run("asset.import", input: ["file": .string(sample.path), "name": "Hills"])
        try #require(added.ok, "\(String(describing: added.error))")
        await session.refreshNow()
        let id = try #require(session.model.assets.first { $0.kind == "terrain" }?.id)
        let file = try #require(session.url(ofAsset: id))
        let original = try Data(contentsOf: file)
        #expect(try original == Data(contentsOf: sample))

        func editor() throws -> StudioFileEditor<TerrainEditorHost> { try #require(try session.openEditor(id)?.editor as? StudioFileEditor<TerrainEditorHost>) }
        func rain() throws -> Double { try #require(try editor().host.model.document).project["rain"] }
        session.model.open(haptic)
        try session.edit(haptic, mass: 3)
        session.model.open(id)
        let start = try rain()
        let document = try #require(try editor().host.model.document)
        var next = document.project
        next["rain"] = start == 2 ? 1 : 2
        document.change(next, undo: try editor().undoManager, name: "Set Rain")
        #expect(session.unsaved == [id, haptic])
        try await until(5, "editor step") { session.model.undoName == "Set Rain" && !session.model.inspectorIsOpen }
        #expect(session.model.unsaved == [id, haptic])
        #expect(await session.save(id))
        #expect(session.unsaved == [haptic])
        #expect(try Data(contentsOf: file) != original)
        session.discardAll()
        await session.close()

        session = try await place.open()
        session.model.open(id)
        #expect(try rain() == (start == 2 ? 1 : 2))
        session.undo()
        try await until(5, "editor follows") { (try? rain()) == start }
        #expect(try Data(contentsOf: file) == original)
        await session.close()
    }

    /// The bake button: ask, start the job in the app's own helper, and give the finished bake to the editor. The bake is tiny.
    @Test func lightBakesFromItsEditor() async throws {
        let place = try await Place(); defer { place.clean() }
        var environment = place.environment()
        environment.worker = helper
        let session = try await ProjectSession.open(at: place.project, environment: environment)
        let made = await session.run("light.create", input: ["name": "Room"])
        try #require(made.ok, "\(String(describing: made.error))")
        for (setting, value) in [("rays", "10"), ("level", "2"), ("epochs", "2")] {
            let answer = await session.run("light.set", input: ["light": "Room", "setting": .string(setting), "value": .string(value)])
            try #require(answer.ok, "\(String(describing: answer.error))")
        }
        await session.refreshNow()
        let id = try #require(session.model.assets.first { $0.kind == "light" }?.id)
        session.model.open(id)
        let host = try #require(try session.openEditor(id)?.editor as? StudioFileEditor<LightEditorHost>).host
        #expect(host.bakes.isEmpty)
        let ask = try #require(host.onBakeRequest)
        ask(); ask()
        #expect(session.questions.count == 1 && session.model.jobs.isEmpty)
        try session.choose("cancel")
        #expect(session.questions.isEmpty)
        ask()
        try session.choose("start")
        // A click asks as well: nothing uses the GPU before the person approves it.
        try await until(20, "waiting") { session.model.jobs.first?.state == .waitingForApproval }
        session.perform(.approve(try #require(session.model.jobs.first?.id)))
        try await until(120, "bake") { session.model.jobs.first?.state.isFinished == true }
        let job = try #require(session.model.jobs.first)
        try #require(job.state == .done, "\(String(describing: job.error))")
        try await until(20, "the editor has it") { host.bakes.count == 1 }
        #expect(session.model.assets.first { $0.kind == "lightbake" }?.name == "Room")
        #expect(host.bakes.first?.pathExtension == "nlightbake" && session.model.drawer == .jobs && session.questions.isEmpty)
        await session.close()

        // Opened again, the editor has it at once.
        let again = try await place.open()
        let next = try #require(try again.openEditor(id)?.editor as? StudioFileEditor<LightEditorHost>).host
        #expect(next.bakes.count == 1)
        await again.close()
    }

    /// Skin asks through its form. Voxel's editor opens too.
    @Test func skinAndVoxelOpen() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        for command in ["skin.create", "voxel.create"] {
            let answer = await session.run(command, input: ["name": .string(command == "skin.create" ? "Arm" : "Rock")])
            try #require(answer.ok, "\(command): \(String(describing: answer.error))")
        }
        await session.refreshNow()
        let skin = try #require(session.model.assets.first { $0.kind == "skin" }?.id), voxel = try #require(session.model.assets.first { $0.kind == "voxel" }?.id)
        session.model.open(voxel)
        #expect(try session.openEditor(voxel)?.editor is StudioFileEditor<VoxelEditorHost>)
        session.model.open(skin)
        let host = try #require(try session.openEditor(skin)?.editor as? StudioFileEditor<SkinEditorHost>).host
        let ask = try #require(host.onTrainRequest)
        ask()
        try await until(10, "form") { session.form != nil }
        #expect(session.form?.command.name == "skin.train" && session.form?.text["skin"] == skin && session.form?.text["name"] == "Arm")
        #expect(session.model.jobs.isEmpty && session.questions.isEmpty)

        // Only a name of the same kind is taken, also by a job that isn't done.
        func job(_ id: Int, _ name: String, _ kind: String) -> JobStatus {
            JobStatus(id: id, request: JobRequest(command: "skin.train", input: [:], lane: .gpu, caller: .hand, sources: [], timeLimit: 60, diskEstimate: 0,
                                                  resultName: name, resultKind: kind, tool: "skin"), state: .running, log: "")
        }
        for (job, name) in [(job(1, "Arm", "cloth"), "Arm"), (job(2, "arm", "skintraining"), "Arm 2")] {
            session.form = nil
            session.model.jobs.append(job)
            ask()
            try await until(10, "form") { session.form != nil }
            #expect(session.form?.text["name"] == name)
        }
        session.model.jobs = []
        await session.close()
    }

    /// The S-11 head is under CC BY 4.0, so its credit is beside every picture of it.
    @Test func faceShowsTheCreditOfItsHead() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let made = await session.run("face.create", input: ["name": "Hero"])
        try #require(made.ok, "\(String(describing: made.error))")
        await session.refreshNow()
        let id = try #require(session.model.assets.first?.id)
        session.model.open(id)
        #expect(try session.openEditor(id)?.editor is StudioFileEditor<FaceEditorHost>)
        session.openForm("face.preview", preset: ["head": "s11"])
        let form = try #require(session.form)
        #expect(form.text["faceProject"] == id)
        await form.run()
        let answer = try #require(form.answer, "\(form.problem ?? "")")
        let credits = CommandFormModel.credits(answer.result)
        #expect(form.picture != nil && credits.count == 1)
        for part in ["S-11", "FaceNinja", "https://faceninja.net/", "https://creativecommons.org/licenses/by/4.0/"] { #expect(credits.first?.contains(part) == true) }
        #expect(!CommandFormModel.rows(answer.result).isEmpty)
        #expect(CommandFormModel.credits(["view": "face", "licenses": []]).isEmpty)
        await session.close()
    }

    /// Start Run asks first. A finished run joins the history of the project it was made from, once.
    @Test func motionKeepsItsRuns() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        for name in ["Walk", "Other"] {
            let answer = await session.run("motion.create", input: ["name": .string(name)])
            try #require(answer.ok, "\(String(describing: answer.error))")
        }
        await session.refreshNow()
        let id = try #require(session.model.assets.first { $0.name == "Walk" }?.id), other = try #require(session.model.assets.first { $0.name == "Other" }?.id)
        session.model.open(other)
        let otherEditor = try #require(try session.openEditor(other)?.editor)
        session.model.open(id)
        let editor = try #require(try session.openEditor(id)?.editor as? StudioFileEditor<MotionEditorHost>)
        #expect(editor.panes.count == 5)
        editor.pane = 3
        #expect(editor.host.workspace == 3)
        let ask = try #require(editor.host.onTrainingRequest)
        ask()
        #expect(session.questions.count == 1 && session.model.jobs.isEmpty)
        try session.choose("start")
        try await until(20, "job") { !session.model.jobs.isEmpty }
        let job = try #require(session.model.jobs.first)
        #expect(job.request.command == "motion.train" && job.request.sources.first?.asset == id)
        session.perform(.cancelJob(job.id))
        try await until(10, "canceled") { session.model.jobs.first?.state == .canceled }

        // A run without the training: only the record matters here.
        let run = try await session.store.stagingFolder().appending(path: "Walk 2.motionrun")
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
        let file = try #require(session.url(ofAsset: id))
        let fields: [String: Any] = ["id": UUID().uuidString, "number": 1, "started": 0, "settings": try Data(contentsOf: file).base64EncodedString(),
                                     "samples": [Any](), "report": ["score": 0.5], "state": "Completed", "fraction": 1]
        try JSONSerialization.data(withJSONObject: fields).write(to: run.appending(path: "Record.json"))
        _ = try await session.store.add(staged: run, name: "Walk 2", kind: "motionrun", tool: "motion",
                                        origin: Origin(command: "motion.train", settings: .object([:]), sources: job.request.sources), caller: .hand)
        await session.refreshNow()
        try await until(10, "the report") { editor.isDirty }
        #expect(session.unsaved == [id] && !otherEditor.isDirty && editor.undoManager.canUndo)
        editor.undoManager.undo()
        try await until(10, "undone") { session.unsaved.isEmpty }
        await session.refreshNow()
        #expect(!editor.isDirty)
        await session.close()

        // Opening never adds anything by itself.
        let again = try await place.open()
        #expect(try again.openEditor(id)?.editor.isDirty == false)
        await again.close()
    }

    /// A job reads the file, so the edits must be in it first.
    @Test func editsAreSavedBeforeAJob() async throws {
        let place = try await Place(); defer { place.clean() }
        let environment = place.environment()
        environment.catalog.registerFile(kind: "light") { try TestEditor($0) }
        let session = try await ProjectSession.open(at: place.project, environment: environment)
        try #require(await session.run("light.create", input: ["name": "Room"]).ok)
        await session.refreshNow()
        let id = try #require(session.model.assets.first?.id)
        session.model.open(id)
        let editor = try #require(try session.openEditor(id)?.editor as? TestEditor)
        let other = examples.appending(path: "../../Neural Light Studio/Examples/Screen.nlightproject").standardizedFileURL
        let edited = try Data(contentsOf: other)
        #expect(edited != editor.data)
        editor.data = edited
        editor.onMake?()
        try session.choose("start")
        try await until(20, "job") { !session.model.jobs.isEmpty || !session.questions.isEmpty }
        let job = try #require(session.model.jobs.first, "\(session.questions.first?.message ?? "")")
        #expect(job.request.sources.first?.sha256 == (try FileHash.sha256(of: other)))
        #expect(try Data(contentsOf: #require(session.url(ofAsset: id))) == edited && session.unsaved.isEmpty)
        session.perform(.cancelJob(job.id))
        try await until(10, "canceled") { session.model.jobs.first?.state == .canceled }
        await session.close()
    }

    @Test func agentChangeNeverReplacesUnsavedEditsSilently() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let id = try await session.importHaptic()
        session.model.open(id)
        try session.edit(id, mass: 3)
        let answer = await session.run("haptic.set", input: ["rules": .string(id), "setting": "gain", "value": "0.25"], caller: .agent)
        #expect(answer.ok, "\(String(describing: answer.error))")
        await session.refreshNow()
        #expect(try session.mass(id) == 3)
        #expect(session.unsaved == [id])
        #expect(await session.save(id) == false)
        try session.choose("replace")
        try await until(5, "saved over it") { session.unsaved.isEmpty }
        #expect(try session.mass(id) == 3)
        // Renamed: the editor saves and reloads at the new address.
        #expect(await session.act("asset.rename", ["asset": .string(id), "name": "Feet"]))
        await session.refreshNow()
        try session.edit(id, mass: 4)
        #expect(await session.save(id))
        #expect(await session.act("project.undo"))
        await session.refreshNow()
        #expect(try session.mass(id) == 3)
        #expect(session.questions.isEmpty)
        await session.close()
    }

    @Test func formsCheckAndRun() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        session.openForm("haptic.create")
        let form = try #require(session.form)
        #expect(await form.run() == false)
        #expect(form.problem == "Name is needed.")
        form.text["name"] = "Steps"
        await form.check()
        #expect(form.problem == nil && form.wasCheck && form.answer?.ok == true)
        #expect(await session.store.assets().isEmpty)
        #expect(await form.run())
        await session.refreshNow()
        let id = try #require(session.model.assets.first?.id)
        session.model.open(id)
        session.form = nil
        session.openForm("haptic.inspect")
        #expect(session.form?.text["rules"] == id)
        #expect(await session.form?.run() == false)
        #expect(session.form?.answer?.ok == true)
        // Every command's form can be made and read.
        for command in AppState.registry.commands {
            session.form = nil
            session.openForm(command.name)
            _ = try? session.form?.input()
            #expect(session.form?.command.name == command.name)
        }
        await session.close()
    }
}
