import Foundation
import GTCore
import Testing
@testable import ClothEditor
@testable import GTApp
@testable import GTShell

/// Cloth is the only studio whose project is a folder, and whose training can go on after it was stopped.
@MainActor @Suite(.serialized) struct ClothAppTests {
    private func openSleeve(_ place: Place, older: Data? = nil) async throws -> (session: ProjectSession, id: String, editor: StudioFileEditor<ClothEditorHost>) {
        let session = try await place.open()
        let made = await session.run("cloth.create", input: ["name": "Sleeve"])
        try #require(made.ok, "\(String(describing: made.error))")
        await session.refreshNow()
        let id = try #require(session.model.assets.first { $0.kind == "cloth" }?.id)
        if let older {
            // As if another program had put a model there, and the person took it over.
            try older.write(to: try #require(session.url(ofAsset: id)).appending(path: "model.replaced.nclothmodel"))
            await session.act("asset.accept", ["asset": .string(id)])
            await session.refreshNow()
            try #require(session.questions.isEmpty)
        }
        session.model.open(id)
        return (session, id, try #require(try session.openEditor(id)?.editor as? StudioFileEditor<ClothEditorHost>))
    }

    @Test func savesAFolder() async throws {
        let place = try await Place(); defer { place.clean() }
        let older = Data("older".utf8), (session, id, editor) = try await openSleeve(place, older: older)
        let folder = try #require(session.url(ofAsset: id)), studio = try #require(editor.host.model.studio), before = studio.documents[0].project.material.arealDensity
        #expect(try folder.pathExtension == "nclothproject" && folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)

        studio.documents[0].project.material.arealDensity = before * 2
        try await until(10, "unsaved") { session.unsaved == [id] }
        #expect(await session.save(id), "\(session.questions.map(\.message))")
        #expect(session.unsaved.isEmpty && !editor.isDirty && session.questions.isEmpty)
        func saved() throws -> Float { try ClothFolder(folder).project.material.arealDensity }
        #expect(try saved() == before * 2)
        #expect(try Data(contentsOf: folder.appending(path: "model.replaced.nclothmodel")) == older)
        // Undo in the project brings the old folder back, and the open editor follows.
        await session.act("project.undo")
        await session.refreshNow()
        #expect(try saved() == before)
        try await until(10, "the editor") { editor.host.model.studio?.documents.first?.project.material.arealDensity == before }
        #expect(!editor.isDirty)
        await session.close()
    }

    /// Train and Resume only open the form. The person starts the job there.
    @Test func resumeFillsInTheForm() async throws {
        let place = try await Place(); defer { place.clean() }
        let (session, id, editor) = try await openSleeve(place)
        let ask = try #require(editor.host.onTrainRequest)
        ask()
        try await until(10, "form") { session.form != nil }
        #expect(session.form?.command.name == "cloth.train" && session.form?.text["cloth"] == id && session.form?.text["name"] == "Sleeve 2")
        #expect(session.model.jobs.isEmpty)
        session.form = nil

        #expect(await session.act("cloth.train", ["cloth": .string(id), "minutes": 7]))
        await session.refreshNow()
        let job = try #require(session.model.jobs.first)
        #expect(!session.model.canResume(job))
        session.perform(.cancelJob(job.id))
        try await until(10, "canceled") { session.model.jobs.first?.state == .canceled }
        // It saved nothing, so there is nothing to go on from.
        #expect(!session.model.canResume(session.model.jobs[0]))
        // What the worker reports after a real stop. ClothModuleTests runs one.
        session.model.jobs[0].metrics = ["resume": .string("gametools cloth train \(id) --resume \(job.id)")]
        #expect(session.model.canResume(session.model.jobs[0]))
        session.perform(.resumeJob(job.id))
        let form = try #require(session.form)
        #expect(form.command.name == "cloth.train" && form.text["cloth"] == id && form.text["resume"] == "\(job.id)" && form.text["minutes"] == "7")
        #expect(session.model.jobs.count == 1)
        session.form = nil

        // A newer job that goes on from it takes the button away, unless it was stopped too.
        var next = JobStatus(id: job.id + 1, request: JobRequest(command: "cloth.train", input: ["resume": .int(job.id)], lane: .gpu, caller: .hand, sources: job.request.sources,
                                                                 timeLimit: 60, diskEstimate: 0, resultName: "Sleeve 2", resultKind: "cloth", tool: "cloth"), state: .running, log: "")
        session.model.jobs.append(next)
        #expect(!session.model.canResume(session.model.jobs[0]))
        next.state = .canceled
        session.model.jobs[1] = next
        #expect(session.model.canResume(session.model.jobs[0]) && !session.model.canResume(next))
        await session.close()
    }

    /// One word, two meanings: Neural Skin's switch for one more file, and the cloth itself.
    @Test func theClothCacheHasItsOwnName() throws {
        func label(_ command: String) throws -> String {
            CommandFormModel.label(try #require(AppState.registry.command(command)?.input.fields.first { $0.name == "cloth" }))
        }
        #expect(try label("skin.train") == "Cloth cache" && label("cloth.train") == "Cloth")
    }
}
