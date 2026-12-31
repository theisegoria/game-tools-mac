import Foundation
import GTCore
import Testing
@testable import GTApp

/// File > Empty Removed Items…
@MainActor @Suite(.serialized) struct RemovedItemsTests {
    @Test func itAsksFirstAndSaysWhatIsLost() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        await session.refreshNow()
        #expect(!session.hasRemoved)
        // Nothing to empty: no question.
        await session.askToEmptyRemoved()
        #expect(session.questions.isEmpty)

        let id = try await session.importHaptic()
        #expect(await session.run("asset.rename", input: ["asset": .string(id), "name": "Steps"]).ok)
        #expect(await session.run("haptic.set", input: ["rules": "Steps", "setting": "gain", "value": "0.7"]).ok)
        #expect(await session.run("haptic.create", input: ["name": "Later"]).ok)
        await session.refreshNow()
        #expect(session.hasRemoved && session.model.undoName == "Add Later")

        await session.askToEmptyRemoved()
        await session.askToEmptyRemoved()                                            // chosen twice, asked once
        let question = try #require(session.questions.first)
        #expect(session.questions.count == 1)
        #expect(question.choices.map(\.id) == ["empty", "cancel"])
        #expect(question.choices.map(\.isDefault) == [false, true])
        #expect(question.choices[0].kind == .destructive && question.choices[1].kind == .cancel)
        for words in ["1 removed item", "can't be brought back", "You can no longer undo:\nChange Steps\nRename Contacts to Steps\nAdd Contacts"] {
            #expect(question.message.contains(words), "\(question.message)")
        }
        #expect(!question.message.contains("Later") && !question.message.contains("redo"), "\(question.message)")

        // After a no nothing happens.
        try session.choose("cancel")
        await session.refreshNow()
        #expect(session.hasRemoved && session.questions.isEmpty)
        #expect(await session.store.history().count == 4)
        await session.askToEmptyRemoved()
        try session.choose("empty")
        try await until(5, "emptied") { !session.hasRemoved }
        #expect(session.questions.isEmpty)
        #expect(session.model.events.first?.text.hasPrefix("Emptied the removed items") == true)
        #expect(session.model.undoName == "Add Later" && session.model.assets.count == 2)
        // The one step that is left works, and then there is nothing more to undo.
        session.undo()
        try await until(5, "undone") { session.model.assets.count == 1 && session.model.undoName == nil }
        await session.close()
    }

    /// An agent made a step while the question was open. The yes was not for that one.
    @Test func itAsksAgainWhenSomethingCameIn() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        for name in ["One", "Two"] { #expect(await session.run("haptic.create", input: ["name": .string(name)]).ok) }
        #expect(await session.act("asset.remove", ["asset": "One"]))
        await session.askToEmptyRemoved()
        #expect(await session.run("haptic.set", input: ["rules": "Two", "setting": "gain", "value": "0.7"], caller: .agent).ok)
        try session.choose("empty")
        try await until(5, "asked again") { !session.questions.isEmpty }
        #expect(session.questions.count == 1 && session.questions[0].message.contains("2 removed items") && session.questions[0].message.contains("changed after you were asked"))
        #expect(await session.store.history().count == 4)
        try session.choose("empty")
        try await until(5, "emptied") { !session.hasRemoved }
        #expect(await session.store.history().isEmpty && session.model.undoName == nil)
        await session.close()
    }

    /// Hundreds of steps don't make an alert that is higher than the screen.
    @Test func aLongHistoryIsShortened() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        for i in 1...12 { #expect(await session.run("haptic.create", input: ["name": .string("N\(i)")]).ok) }
        for _ in 1...12 { #expect(await session.run("project.undo").ok) }
        await session.askToEmptyRemoved()
        let text = try #require(session.questions.first?.message)
        #expect(text.contains("12 removed items") && text.contains("You can no longer redo:\nAdd N1\nAdd N2") && text.contains("and 6 more steps"), "\(text)")
        #expect(!text.contains("undo:") && text.split(separator: "\n").count < 14, "\(text)")
        await session.close()
    }

    /// The command line and agents have no such command, and what a program writes too late is told in the window.
    @Test func noCommandForItAndALateSaveIsTold() async throws {
        #expect(!AppState.registry.commands.contains { $0.name.contains("empty") || $0.summary.hasPrefix("Empty") || $0.name.contains("removed") })
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open(), id = try await session.importHaptic()
        let file = open(try #require(session.url(ofAsset: id)).path, O_WRONLY)
        #expect(await session.act("asset.remove", ["asset": .string(id)]))
        await session.refreshNow()
        #expect(session.questions.isEmpty)
        #expect(write(file, "late", 4) == 4)
        close(file)
        // Before it is deleted, the person hears of it.
        await session.askToEmptyRemoved()
        #expect(session.questions.count == 2 && session.questions[0].message.contains("wrote to Contacts") && session.questions[0].message.contains(".gametools/removed/"))
        #expect(session.questions.last?.choices.first?.id == "empty")
        await session.close()
    }
}
