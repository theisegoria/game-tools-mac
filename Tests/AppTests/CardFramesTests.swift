import Foundation
import GTCore
import GTShell
import Testing
@testable import GTApp

@Suite(.serialized) @MainActor struct CardFramesTests {
    /// Every plan names a command, values and fields that exist, so a renamed view can't silently stop a card.
    @Test func thePlansFitTheCommands() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let facts: JSONValue = ["duration": 2, "motions": [["name": "Walk", "frames": 40]]]
        for kind in ["material", "ntex", "motion", "face", "skin", "skintraining", "cloth", "terrain", "voxel"] {
            let plan = try #require(PlayPlan.plan(kind: kind, facts: facts), "\(kind)")
            let command = try #require(session.environment.registry.command(plan.command), "\(plan.command)")
            #expect(plan.inputs.count > 1 && command.input.fields.contains { $0.position == 0 })
            for (name, value) in plan.inputs.flatMap(\.self) {
                let field = try #require(command.input.fields.first { $0.name == name }, "\(plan.command) has no \(name)")
                if case .choice(let names) = field.kind { #expect(names.contains(value.stringValue ?? ""), "\(plan.command): \(value)") }
            }
        }
        #expect(PlayPlan.plan(kind: "haptic", facts: facts) == nil)
        #expect(PlayPlan.plan(kind: "face", facts: .null) == nil && PlayPlan.plan(kind: "cloth", facts: .null) == nil)
        await session.close()
    }

    /// The pointer on a card makes pictures, keeps them, and leaves nothing in the log or the history.
    @Test func aCardMoves() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let made = await session.run("motion.create", input: ["name": "Walk"])
        try #require(made.ok, "\(String(describing: made.error))")
        await session.refreshNow()
        let row = try #require(session.model.assets.first { $0.kind == "motion" })
        let events = session.model.events.count, undo = session.model.undoName
        let play = try #require(await session.model.play(row))
        #expect(play.frames.count == PlayPlan.count)
        let again = try #require(await session.model.play(row))
        #expect(again.frames.first === play.frames.first)
        #expect(session.model.events.count == events && session.model.undoName == undo)
        await session.close()
    }

    /// The welcome window shows what is in a project, and never fails because of what lies there.
    @Test func aProjectHasACover() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let made = await session.run("motion.create", input: ["name": "Walk"])
        try #require(made.ok, "\(String(describing: made.error))")
        await session.refreshNow()
        let cover = place.project.appending(path: ProjectCover.path)
        try await until(10, "a cover") { FileManager.default.fileExists(atPath: cover.path) }
        await session.close()
        let glance = await ProjectCover.glance(at: place.project)
        #expect(glance.isThere && glance.assets == 1 && glance.cover != nil)
        try Data("no picture".utf8).write(to: cover)
        #expect(await ProjectCover.glance(at: place.project).cover == nil)
        #expect(await !ProjectCover.glance(at: place.project.appending(path: "nowhere")).isThere)
    }
}
