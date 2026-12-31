import Foundation
@testable import GTApp
import GTCore
import GTShell
import Testing

/// What the window shows when two assets are compared, with the real tools.
@MainActor @Suite(.serialized) struct CompareSourceTests {
    @Test func twoMaterialsAreCompared() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open(), picture = try place.picture().path
        for (name, preset) in [("Brick", "stone"), ("Plate", "bare-metal")] {
            let answer = await session.run("material.import", input: ["picture": .string(picture), "name": .string(name), "size": 64, "preset": .string(preset)])
            try #require(answer.ok, "\(String(describing: answer.error))")
        }
        await session.refreshNow()
        let a = try #require(session.model.assets.first { $0.name == "Brick" }), b = try #require(session.model.assets.first { $0.name == "Plate" })
        let steps = await session.store.history().count, events = session.model.events.count

        let maps = await session.model.compare.maps(a, b)
        #expect(maps.count > 2 && Set(maps.map(\.id)).count == maps.count)
        let map = try #require(maps.first)
        #expect(await session.model.compare.picture(a, map) != nil)
        #expect(await session.model.compare.picture(b, map) != nil)

        let found = await session.model.compare.differences(a, b)
        #expect(found.problem == nil && !found.settings.isEmpty)
        #expect(found.settings.allSatisfy { $0.first != $0.second })
        // Looking at two assets changes nothing and leaves nothing in the log.
        #expect(await session.store.history().count == steps && session.model.events.count == events)
    }

    @Test func aMissingFileSaysSo() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let gone = ShellAsset(id: "gone", name: "Gone", kind: "material", tool: "material", state: .missing)
        #expect(await session.model.compare.differences(gone, gone).problem != nil)
        #expect(await session.model.compare.maps(gone, gone).isEmpty)
    }
}
