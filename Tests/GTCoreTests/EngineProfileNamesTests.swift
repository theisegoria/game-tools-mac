import Foundation
import Testing
@testable import GTCore

@Suite struct EngineProfileNamesTests {
    @Test func onlyProfilesThatWorkAreListed() throws {
        let shipped = try #require(EngineProfile.shippedFolder)
        #expect(EngineProfile.names(in: [shipped]) == ["blender", "generic"])
        let folder = FileManager.default.temporaryDirectory.appending(path: "gt-names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let good = try String(contentsOf: shipped.appending(path: "generic.json"), encoding: .utf8)
        try good.replacing("\"generic\"", with: "\"mine\"").write(to: folder.appending(path: "mine.json"), atomically: true, encoding: .utf8)
        // One with another name inside, one that is damaged, and one that is no profile.
        try good.write(to: folder.appending(path: "other.json"), atomically: true, encoding: .utf8)
        try "{".write(to: folder.appending(path: "damaged.json"), atomically: true, encoding: .utf8)
        try "Notes".write(to: folder.appending(path: "Notes.txt"), atomically: true, encoding: .utf8)
        #expect(EngineProfile.names(in: [folder, folder.appending(path: "missing"), shipped]) == ["blender", "generic", "mine"])
    }
}
