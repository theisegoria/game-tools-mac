import Foundation
import GTCore
import MaterialLabKit
import MaterialModule
import SwiftUI
import Synchronization
import Testing
@testable import StudioEditors

@Suite(.serialized) @MainActor struct MaterialEditorTests {
    /// A real project, so every command does what it does in the app.
    @MainActor final class Bench {
        let folder: Folder, project: ProjectStore, desk = Desk()
        let registry = CommandRegistry(modules: [MaterialModule.self])
        var pressing = false
        var session: MaterialSession!

        init(size: Int = 64) async throws {
            folder = try Folder()
            project = try await ProjectStore.create(at: folder.url.appending(path: "Game", directoryHint: .isDirectory))
            let picture = try MaterialSample.picture(in: folder.url, size: size)
            let answer = await call("material.import", ["picture": .string(picture.path), "name": "Brick", "preset": "red-brick"])
            if let error = answer.error { throw error }
        }
        func call(_ name: String, _ input: JSONValue) async -> CommandAnswer {
            await registry.run(name, input: input, context: CommandContext(caller: .hand, project: project, jobs: nil))
        }
        func context() async throws -> EditorContext {
            let asset = try #require(await project.assets().first)
            return EditorContext(asset: asset, url: project.url(of: asset), run: { [unowned self] name, input in
                desk.asked.append((name, input))
                if let planned = desk.answers[name] { return planned }
                return await call(name, input)
            })
        }
        func open(_ derive: (@Sendable (MaterialSource, MaterialRecipe, Int, @escaping @Sendable (Float) -> Void) async throws -> DerivedMaterial)? = nil,
                  reading: (@Sendable (URL) async throws -> MaterialFile)? = nil) async throws {
            var work = MaterialSession.Work()
            if let reading { work.open = reading }
            work.isPressing = { [unowned self] in pressing }
            work.settle = .milliseconds(30)
            if let derive { work.derive = derive }
            session = MaterialSession(try await context(), work: work)
            try await waitUntil("the material opens") { session.preview != nil && session.progress == nil }
        }
        func drag(_ values: [Float]) async throws {
            pressing = true
            for value in values {
                var next = session.recipe
                next.roughnessBase = value
                session.edit(next)
                try await Task.sleep(for: .milliseconds(15))
            }
        }
        func idle() async throws { try await waitUntil("the session rests") { !session.hasUnsavedEdit && session.progress == nil } }
    }

    /// Evening out the light is done once, in the base colour. A change of something else must not mark that slider as changed.
    @Test func anEvenedMaterialStaysUnmarkedAfterAnotherChange() async throws {
        let bench = try await Bench()
        try await bench.open()
        let session = bench.session!
        #expect(session.change.evenedOut && session.recipe.albedoEqualize == session.baseline.albedoEqualize)
        try await bench.drag([0.31])
        bench.pressing = false
        try await waitUntil("the change is saved") { bench.desk.count("material.derive") == 1 && !session.hasUnsavedEdit }
        try await bench.idle()
        #expect(session.change.evenedOut && session.recipe.albedoEqualize == session.baseline.albedoEqualize)
    }

    @Test func oneDragIsOneCommandAndOneUndoStep() async throws {
        let bench = try await Bench()
        try await bench.open()
        let session = bench.session!, before = session.recipe.roughnessBase, hash = session.context.asset.sha256
        try await bench.drag([0.31, 0.32, 0.33, 0.34, 0.35])
        try await Task.sleep(for: .milliseconds(150))
        #expect(bench.desk.asked.isEmpty)                                   // held still, not let go
        #expect(session.recipe.roughnessBase == 0.35)
        #expect(try await bench.context().asset.sha256 == hash)
        #expect(session.preview?.recipe.roughnessBase == 0.35)              // previewed all the same

        bench.pressing = false
        try await waitUntil("the command ends") { bench.desk.count("material.derive") == 1 && !session.hasUnsavedEdit }
        try await bench.idle()
        try await Task.sleep(for: .milliseconds(150))
        #expect(bench.desk.asked.count == 1)
        let input = try #require(bench.desk.asked.first?.input)
        #expect(input == ["material": .string(session.context.asset.id), "roughness": 0.35])
        #expect(session.context.asset.sha256 != hash && session.problem == nil)
        #expect(abs(session.recipe.roughnessBase - 0.35) < 1e-4)

        // One undo step brings the file, and then the editor, all the way back.
        _ = try await bench.project.undo()
        #expect(try await bench.context().asset.sha256 == hash)
        session.update(try await bench.context())
        try await waitUntil("the editor follows") { abs(session.recipe.roughnessBase - before) < 1e-4 }
        try await bench.idle()
        #expect(bench.desk.asked.count == 1)
    }

    @Test func arrowKeysInARowAreOneCommand() async throws {
        let bench = try await Bench()
        try await bench.open()
        for step in 1...4 {
            var next = bench.session.recipe
            next.heightStrength = Float(step) / 100
            bench.session.edit(next)
        }
        try await bench.idle()
        #expect(bench.desk.asked.map { $0.input["heightStrength"] } == [0.04])
    }

    @Test func aFailedCommandPutsTheSettingsBack() async throws {
        let bench = try await Bench()
        try await bench.open()
        let before = bench.session.recipe
        bench.desk.answers["material.derive"] = CommandAnswer(command: "material.derive", error: CommandError("asset.changedOutside", "Changed by another program."))
        try await bench.drag([0.9])
        bench.pressing = false
        try await waitUntil("the error shows") { bench.session.problem != nil }
        try await bench.idle()
        #expect(bench.session.recipe == before)
        #expect(bench.desk.asked.count == 1)
        try await draw(MaterialEditor(session: bench.session))
    }

    /// The first change is held up, and ends after the second.
    @Test func staleDerivationsAreDropped() async throws {
        actor Gate {
            var stopped: [Float] = [], started: [Float] = []
            func start(_ value: Float) { started.append(value) }
            func stop(_ value: Float) { stopped.append(value) }
        }
        let gate = Gate(), bench = try await Bench()
        try await bench.open { source, recipe, size, progress in
            await gate.start(recipe.roughnessBase)
            // Made in full, like a run that was past its last check when it was stopped.
            let made = try MaterialEngine.derive(source: source, recipe: recipe, size: size, control: DerivationControl { _ in })
            if recipe.roughnessBase == 0.2 {
                do { try await Task.sleep(for: .seconds(1)) } catch { await gate.stop(0.2) }
            }
            return made
        }
        let session = bench.session!
        var next = session.recipe
        next.roughnessBase = 0.2; session.edit(next)
        try await Task.sleep(for: .milliseconds(5))
        next.roughnessBase = 0.7; session.edit(next)
        try await waitUntil("the newer one shows") { session.preview?.recipe.roughnessBase == 0.7 }
        try await bench.idle()
        try await Task.sleep(for: .milliseconds(200))
        #expect(session.preview?.recipe.roughnessBase == 0.7)
        #expect(await gate.stopped == (await gate.started.contains(0.2) ? [0.2] : []))
        #expect(await gate.started.contains(0.2))
        #expect(bench.desk.asked.map { $0.input["roughness"] } == [0.7])
    }

    /// The editor and the command must agree on what each change means.
    @Test func theCommandMakesWhatThePreviewShows() async throws {
        let bench = try await Bench()
        try await bench.open()
        let session = bench.session!
        let names = Set(try #require(bench.registry.command("material.derive")).input.fields.map(\.name))
        let edits: [(String, (inout MaterialRecipe) -> Void)] = [
            ("metal on", { $0.assignedMetalnessEnabled = true; $0.assignedMetalness = 0.4 }),
            ("metal off", { $0.assignedMetalnessEnabled = false }),
            ("several", { $0.normalStrength = 2; $0.aoStrength = 0.5; $0.tileMetres = 1.5; $0.heightPolarity = -1; $0.bentNormalEnabled = true; $0.normalYDown = true }),
            ("wrap", { $0.tileWrap.toggle() }),
        ]
        for (what, edit) in edits {
            var next = session.recipe
            edit(&next)
            session.edit(next)
            let wanted = session.recipe
            try await bench.idle()
            #expect(session.problem == nil, "\(what)")
            #expect(session.change.input(from: session.recipe, to: wanted).isEmpty, "\(what)")
            let sent = try #require(bench.desk.asked.last?.input)
            guard case .object(let fields) = sent else { continue }
            #expect(Set(fields.keys).isSubset(of: names), "\(what)")
        }
        session.choose(preset: "fabric")
        let wanted = session.recipe
        try await bench.idle()
        #expect(session.recipe.preset == .fabric && session.recipe.materialPreset == nil && session.recipe.normalYDown)
        #expect(session.recipe.roughnessBase == wanted.roughnessBase && session.problem == nil)
        #expect(bench.desk.asked.count == edits.count + 1)
    }

    /// An asset can go away while closing the project waits for its session.
    @Test func closingDuringASlowLoadEndsTheWait() async throws {
        let bench = try await Bench(), isSlow = Mutex(true)
        defer { isSlow.withLock { $0 = false } }
        var work = MaterialSession.Work()
        work.open = { url in
            while isSlow.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
            return try MaterialFile(url)
        }
        let session = MaterialSession(try await bench.context(), work: work)
        var isBack = false
        let waiting = Task { let problem = await session.flush(); isBack = true; return problem }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!isBack && session.phase == .loading)       // it does wait for a load that still counts
        session.close()
        try await waitUntil("the wait ends", seconds: 5) { isBack }
        #expect(await waiting.value == nil)
        #expect(await session.flush() == nil)               // and so does one that starts after closing
    }

    /// Reading fails while an edit waits, and works again later.
    @Test func anEditSurvivesAnUnreadableMoment() async throws {
        let bench = try await Bench(), broken = Mutex(false)
        try await bench.open(reading: { url in
            if broken.withLock({ $0 }) { throw CocoaError(.fileReadNoPermission) }
            return try MaterialFile(url)
        })
        let session = bench.session!, context = session.context
        try await bench.drag([0.31])
        broken.withLock { $0 = true }
        session.update(EditorContext(asset: context.asset, url: context.url.appending(path: "../\(context.url.lastPathComponent)"), run: context.run))
        try await waitUntil("it fails") { if case .failed = session.phase { true } else { false } }
        bench.pressing = false
        try await Task.sleep(for: .milliseconds(150))
        // Not sent and not lost: closing would say so.
        #expect(bench.desk.count("material.derive") == 0 && session.hasUnsavedEdit)
        broken.withLock { $0 = false }
        session.retry()
        #expect(await session.flush() == nil)
        #expect(bench.desk.count("material.derive") == 1 && !session.hasUnsavedEdit)
        #expect(try await bench.registry.run("material.inspect", input: ["material": .string(context.asset.id)],
                                             context: CommandContext(caller: .hand, project: bench.project, jobs: nil)).ok)
        #expect(abs(try MaterialFile(context.url).recipe.roughnessBase - 0.31) < 1e-3)
    }

    @Test func aClosedTabStopsItsPreview() async throws {
        let bench = try await Bench(), slow = Mutex(false), stopped = Mutex(false)
        try await bench.open { source, recipe, size, report in
            if slow.withLock({ $0 }) {
                do { try await Task.sleep(for: .seconds(60)) } catch { stopped.withLock { $0 = true }; throw error }
            }
            return try await MaterialEngine.derive(source: source, recipe: recipe, size: size, progress: report)
        }
        let session = bench.session!
        slow.withLock { $0 = true }
        try await bench.drag([0.31])
        #expect(session.progress != nil)
        session.close()
        try await waitUntil("it stops") { stopped.withLock { $0 } }
        #expect(session.progress == nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(bench.desk.asked.isEmpty)
    }

    @Test func anUnreadableMaterialSaysSo() async throws {
        let folder = try Folder(), desk = Desk()
        let session = MaterialSession(EditorContext(asset: MaterialSample.asset(), url: folder.url, run: desk.run))
        try await waitUntil("it fails") { if case .failed = session.phase { true } else { false } }
        #expect(try await draw(MaterialEditor(session: session)) > 3)
        #expect(try await draw(MaterialRecipePanel(session: session), width: 280) > 3)
    }

    @Test(arguments: [false, true]) func drawsWithoutAWindow(dark: Bool) async throws {
        let bench = try await Bench(size: 128)
        try await bench.open()
        try await draw(MaterialEditor(session: bench.session), dark: dark)       // 3D draws only on a real screen
        bench.session.mode = .flat
        #expect(try await draw(MaterialEditor(session: bench.session), dark: dark) > 20)
        bench.session.advanced = true
        #expect(try await draw(MaterialRecipePanel(session: bench.session), width: 280, height: 1400, dark: dark) > 5)
    }
}
