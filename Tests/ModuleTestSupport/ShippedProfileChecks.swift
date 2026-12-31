import Foundation
@testable import GTCore
import Testing

/// Exports with a shipped profile and with the same one that also says "normalY": "+y", and compares every byte.
/// Only the profile's hash and its direction in the origin files may differ.
func expectSameWithPlusY(_ name: String, _ project: ProjectStore, _ folder: URL, export: (JSONValue) async throws -> CommandAnswer) async throws {
    let shipped = try #require(EngineProfile.shippedFolder).appending(path: name + ".json")
    guard case .object(var fields) = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: shipped)) else { Issue.record("no profile"); return }
    #expect(fields["normalY"] == nil)
    fields["normalY"] = "+y"
    let before = folder.appending(path: "before-\(name)-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: before) }
    try JSONValue.object(fields).data().write(to: before)
    let now = try await export(["profile": .string(name), "name": "Now"]), then = try await export(["profileFile": .string(before.path), "name": "Then"])
    #expect(now.ok && then.ok && now.warnings == then.warnings, "\(now) \(then)")
    let root = project.root.appending(path: "Exports/\(name)")
    func files(_ place: String) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: root.appending(path: place).path).filter {
            (try? FileManager.default.attributesOfItem(atPath: root.appending(path: "\(place)/\($0)").path)[.type] as? FileAttributeType) == .typeRegular
        }.sorted()
    }
    let all = try files("Now")
    #expect(all == (try files("Then")) && all.count > 2)
    for file in all {
        let a = try Data(contentsOf: root.appending(path: "Now/\(file)")), b = try Data(contentsOf: root.appending(path: "Then/\(file)"))
        guard file.hasSuffix("/origin.json") else { #expect(a == b, "\(file)"); continue }
        func plain(_ data: Data) throws -> JSONValue {
            guard case .object(var note) = try JSONDecoder().decode(JSONValue.self, from: data), case .object(var settings)? = note["settings"] else { return .null }
            settings["profileSHA256"] = nil; settings["normalY"] = nil
            note["settings"] = .object(settings)
            return .object(note)
        }
        #expect(try plain(a) == plain(b) && plain(a) != .null, "\(file)")
    }
}
