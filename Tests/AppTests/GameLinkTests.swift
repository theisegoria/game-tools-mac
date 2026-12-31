import Foundation
import GTCore
import Testing
@testable import GTApp
@testable import LinkModule

/// "Send to Game", always with a channel folder of its own. The scheme sets one that doesn't exist, in case a test forgets.
@MainActor @Suite(.serialized) struct GameLinkTests {
    private func sent(_ root: URL) -> [String] { ((try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? []).sorted() }

    @Test func sendsAtOnceExceptTerrain() async throws {
        let place = try await Place(); defer { place.clean() }
        let root = place.folder.appending(path: "Link")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try await LinkChannel.$testRoot.withValue(root) {
            let session = try await place.open()
            for (command, name) in [("face.create", "Hero"), ("face.create", "Old Hero"), ("terrain.create", "Valley"), ("cloth.create", "Sleeve")] {
                let made = await session.run(command, input: ["name": .string(name)])
                try #require(made.ok, "\(command): \(String(describing: made.error))")
            }
            await session.refreshNow()
            @MainActor func id(_ name: String) throws -> String { try #require(session.model.assets.first { $0.name == name }?.id) }
            #expect(session.model.forGames.contains("face") && session.model.forGames.contains("terrain") && !session.model.forGames.contains("cloth"))

            // A new terrain asks, and nothing is sent before the answer.
            let valley = try id("Valley"), old = try id("Old Hero"), hero = try id("Hero")
            session.perform(.sendToGame(valley))
            try await until(10, "the question") { !session.questions.isEmpty }
            #expect(session.questions.first?.choices.map(\.id) == ["terrain", "scatter", "cancel"])
            try session.choose("cancel")
            try await Task.sleep(for: .milliseconds(200))
            #expect(sent(root).isEmpty && session.questions.isEmpty)

            // A game can't know a name with a space, so the form proposes another one.
            session.perform(.sendToGame(old))
            try await until(10, "the form") { session.form != nil }
            #expect(session.form?.command.name == "link.send" && session.form?.text["id"] == "Old-Hero")
            #expect(session.form?.text["asset"] == old && sent(root).isEmpty)
            session.form = nil

            // Everything else goes at once. No game listens, and the person hears that.
            session.perform(.sendToGame(hero))
            try await until(30, "the answer") { !session.questions.isEmpty }
            let text = session.questions.first.map { $0.title + " " + $0.message } ?? ""
            #expect(!sent(root).isEmpty && text.contains("Hero") && text.contains("preview"), "\(text)")

            // The command list has it as a form, and the sheet shows the answer.
            session.perform(.run("link.status"))
            let form = try #require(session.form)
            await form.run()
            let status = try #require(form.answer), rows = CommandFormModel.rows(status.result)
            #expect(form.problem == nil && status.result["state"] == "waiting" && status.result["sent"]?["id"] == "Hero", "\(status)")
            #expect(rows.contains { $0.0 == tr("State") && $0.1.lowercased() == tr("waiting") } && rows.contains { $0.1 == "Hero" }, "\(rows)")
            await session.close()
        }
    }
}
