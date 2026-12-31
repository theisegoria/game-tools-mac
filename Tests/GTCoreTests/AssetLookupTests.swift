import Foundation
import Testing
@testable import GTCore

/// Names only have to be unique within one kind.
@Suite struct AssetLookupTests {
    private struct Box: ~Copyable {
        let base: URL, store: ProjectStore
        init() async throws {
            _ = CommandBench.state
            base = FileManager.default.temporaryDirectory.appending(path: "gt-lookup-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            store = try await ProjectStore.create(at: base.appending(path: "Game"))
        }
        deinit { try? FileManager.default.removeItem(at: base) }
        func add(_ name: String, _ kind: String) async throws -> Asset {
            let file = try await store.stagingFolder().appending(path: "x.\(kind)")
            try Data("\(name) \(kind)".utf8).write(to: file)
            return try await store.add(staged: file, name: name, kind: kind, tool: "t", origin: Origin(command: "t.make", settings: [:], sources: []), caller: .hand)
        }
        func error(_ reference: String?, _ kinds: [String], or others: [String] = [], next: [String: String] = [:]) async -> CommandError? {
            do { _ = try await store.asset(reference, kinds: kinds, or: others, next: next); return nil } catch { return error as? CommandError }
        }
    }

    @Test func aNameIsLookedUpAmongTheKindsThatFit() async throws {
        let b = try await Box()
        let material = try await b.add("Brick", "material"), texture = try await b.add("Brick", "ntex")
        #expect(try await b.store.asset("Brick", kinds: ["material"]).asset == material)
        #expect(try await b.store.asset("Brick", kinds: ["ntex"]).asset == texture)
        let found = try await b.store.asset(texture.id, kinds: ["ntex"])
        #expect(found.asset == texture && found.state == .current && found.url == b.store.url(of: texture))

        // The first kinds win. The others are for when nothing else has the name.
        #expect(try await b.store.asset("Brick", kinds: ["ntex"], or: ["material"]).asset == texture)
        #expect(try await b.store.asset("Brick", kinds: ["voxel"], or: ["material"]).asset == material)

        // Two that fit, and commands that take every kind: the answer lists the ids with their kinds.
        let both = await b.error("Brick", ["material", "ntex"])
        #expect(both?.code == "asset.ambiguous" && both?.message.contains("material \(material.id)") == true && both?.message.contains("ntex \(texture.id)") == true)
        await #expect(throws: CommandError.self) { try await b.store.asset("Brick") }
    }

    @Test func whatDoesNotFitSaysWhy() async throws {
        let b = try await Box()
        let material = try await b.add("Brick", "material")
        let wrong = await b.error("Brick", ["ntex"], or: ["voxel"])
        #expect(wrong?.code == "usage.wrongKind" && wrong?.message == "\"Brick\" is a material. This needs a ntex or voxel." && wrong?.next == "Choose a ntex or voxel asset.")
        #expect(await b.error(material.id, ["ntex"], next: ["material": "Train it first."])?.next == "Train it first.")
        #expect(await b.error("Stone", ["ntex"])?.code == "asset.notFound")
        #expect(await b.error(nil, ["ntex"])?.code == "asset.notFound")
        try FileManager.default.removeItem(at: b.store.url(of: material))
        let gone = await b.error("Brick", ["material"])
        #expect(gone?.code == "asset.missing" && gone?.next?.contains("Assets/Brick.material") == true)
    }

    @Test func aNameIsOnlyTakenWithinItsKind() async throws {
        let b = try await Box()
        _ = try await b.add("Brick", "material")
        #expect(await !b.store.isTaken("Brick", kind: "ntex"))
        #expect(await b.store.isTaken("brick", kind: "material"))
    }
}
