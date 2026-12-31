import Foundation
import GTCore
import Testing

/// What every capture from a tool's iPhone app must do when `asset.import` gets it: become one asset that the tool reads, leave with one undo,
/// and leave nothing at all when it is damaged. Gives the origin's settings and the facts that `<tool>.inspect` shows.
@discardableResult
func checkCapture(_ capture: URL, damaged: URL, by module: any ToolModule.Type, kind: String, asset field: String,
                  sourceLocation: SourceLocation = #_sourceLocation) async throws -> (settings: JSONValue, facts: JSONValue, answer: CommandAnswer, stored: URL) {
    let folder = FileManager.default.temporaryDirectory.appending(path: "gt-capture-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let project = try await ProjectStore.create(at: folder.appending(path: "Game", directoryHint: .isDirectory))
    let registry = CommandRegistry(modules: [ProjectModule.self, module])
    #expect(registry.captures.count == 1 && registry.problems(plainText: []).filter { $0.hasPrefix(".") } == [], sourceLocation: sourceLocation)
    func run(_ name: String, _ input: JSONValue, dry: Bool = false) async -> CommandAnswer {
        await registry.run(name, input: input, context: CommandContext(caller: .cli, project: project, jobs: nil, dryRun: dry))
    }
    func files() throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: project.root.path).filter { $0.hasPrefix("Assets/") || $0.hasPrefix(".gametools/staging/") }.sorted()
    }
    let before = try FileHash.sha256(of: capture)

    let bad = await run("asset.import", ["file": .string(damaged.path)])
    #expect(bad.error?.code == "asset.badCapture" && bad.error?.next?.isEmpty == false, "\(String(describing: bad.error))", sourceLocation: sourceLocation)
    let dry = await run("asset.import", ["file": .string(capture.path)], dry: true)
    #expect(dry.ok && dry.result["kind"]?.stringValue == kind, "\(String(describing: dry.error))", sourceLocation: sourceLocation)
    #expect(await project.assets().isEmpty, sourceLocation: sourceLocation)
    #expect(try files() == [], sourceLocation: sourceLocation)

    let made = await run("asset.import", ["file": .string(capture.path), "name": "Taken"])
    if let error = made.error { throw error }
    let asset = try #require(await project.assets().first, sourceLocation: sourceLocation)
    #expect(asset.kind == kind && asset.name == "Taken" && asset.origin?.command == "asset.import", sourceLocation: sourceLocation)
    // One asset, and no copy of the capture beside it.
    #expect(try files().allSatisfy { $0 == asset.path || $0.hasPrefix(asset.path + "/") }, sourceLocation: sourceLocation)
    #expect(!made.warnings.isEmpty, sourceLocation: sourceLocation)
    let settings = asset.origin?.settings ?? .null
    #expect(settings["file"]?.stringValue == capture.lastPathComponent && UUID(uuidString: settings["capture"]?.stringValue ?? "") != nil, sourceLocation: sourceLocation)

    // No path of this Mac, in the project's list or in the asset.
    let stored = project.url(of: asset)
    let written = [project.root.appending(path: "project.json"), stored] + (FileManager.default.enumerator(at: stored, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
    for file in written {
        guard let data = try? Data(contentsOf: file) else { continue }
        for secret in [folder.lastPathComponent, capture.deletingLastPathComponent().path, NSHomeDirectory()] {
            #expect(data.range(of: Data(secret.utf8)) == nil, "\(file.lastPathComponent)", sourceLocation: sourceLocation)
        }
    }
    let seen = await run("\(module.descriptor.id).inspect", [field: "Taken"])
    #expect(seen.ok && seen.result["state"] == "current", "\(String(describing: seen.error))", sourceLocation: sourceLocation)

    let kept = folder.appending(path: stored.lastPathComponent)
    try FileManager.default.copyItem(at: stored, to: kept)
    #expect(try await project.undo() != nil, sourceLocation: sourceLocation)
    #expect(await project.assets().isEmpty, sourceLocation: sourceLocation)
    #expect(try files() == [], sourceLocation: sourceLocation)
    #expect(try await project.undo() == nil, "one step", sourceLocation: sourceLocation)
    #expect(try FileHash.sha256(of: capture) == before, "the capture stays as it was", sourceLocation: sourceLocation)
    await project.close()
    return (settings, seen.result["facts"] ?? .null, made, kept)
}

/// A folder for a test's captures, removed afterwards.
final class CaptureFolder {
    let url = FileManager.default.temporaryDirectory.appending(path: "gt-shots-\(UUID().uuidString)", directoryHint: .isDirectory)
    init() throws {
        // Each suite sets its own before a project opens; this is for one that doesn't.
        setenv("GAMETOOLS_STATE_DIR", FileManager.default.temporaryDirectory.appending(path: "gt-capture-state-\(getpid())").path, 0)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    /// A copy whose file `path` has one byte changed.
    func damaged(_ capture: URL, _ path: String) throws -> URL {
        let copy = url.appending(path: "Damaged.\(capture.pathExtension)", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: capture, to: copy)
        let file = copy.appending(path: path)
        var data = try Data(contentsOf: file)
        data[data.count / 2] ^= 1
        try data.write(to: file)
        return copy
    }
}
