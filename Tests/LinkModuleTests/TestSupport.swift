import Foundation
import GTCore
import FaceModule
import HapticModule
import LightModule
import MotionModule
import SkinModule
import TerrainModule
import VoxelModule
@testable import LinkModule

let tools = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../..").standardizedFileURL
final class Marker {}
let products = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent()

/// A real project and a private place for channels, both in a temporary folder.
final class Bench: Sendable {
    let folder: URL, channels: URL
    let project: ProjectStore
    let registry = CommandRegistry(modules: [ProjectModule.self, HapticModule.self, TerrainModule.self, LightModule.self, SkinModule.self,
                                             VoxelModule.self, MotionModule.self, FaceModule.self, LinkModule.self])

    init() async throws {
        let temporary = FileManager.default.temporaryDirectory
        setenv("GAMETOOLS_STATE_DIR", temporary.appending(path: "gt-link-state-\(getpid())").path, 1)
        folder = temporary.appending(path: "gt-link-\(UUID().uuidString)", directoryHint: .isDirectory)
        channels = folder.appending(path: "Channels", directoryHint: .notDirectory)
        try LinkChannel.makePrivate(folder)
        try LinkChannel.makePrivate(channels)
        project = try await ProjectStore.create(at: folder.appending(path: "Game", directoryHint: .isDirectory))
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    func run(_ name: String, _ input: JSONValue, caller: Caller = .hand, dry: Bool = false, root: URL? = nil) async -> CommandAnswer {
        await LinkChannel.$testRoot.withValue(root ?? channels) {
            await registry.run(name, input: input, context: CommandContext(caller: caller, project: project, jobs: nil, dryRun: dry))
        }
    }
    @discardableResult
    func ok(_ name: String, _ input: JSONValue, dry: Bool = false) async throws -> CommandAnswer {
        let answer = await run(name, input, dry: dry)
        if let error = answer.error { throw error }
        return answer
    }

    /// Brings in one of a studio's example files. Returns its place in the project.
    @discardableResult
    func add(_ example: String, as name: String) async throws -> URL {
        try await ok("asset.import", ["file": .string(tools.appending(path: example).path), "name": .string(name)])
        return project.url(of: try await project.asset(name))
    }

    /// A finished run made of given files, as a job would add it. Nothing is trained.
    func finished(_ name: String, kind: String, ending: String, from source: String? = nil, files: [String: Data]) async throws -> URL {
        let folder = try await project.stagingFolder().appending(path: "\(name).\(ending)", directoryHint: .isDirectory)
        for (path, data) in files {
            let file = folder.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }
        var sources: [AssetSource] = []
        if let source { let asset = try await project.asset(source); sources = [AssetSource(asset: asset.id, sha256: asset.sha256, role: asset.kind)] }
        let asset = try await project.add(staged: folder, name: name, kind: kind, tool: kind, origin: Origin(command: "test", settings: [:], sources: sources), caller: .hand)
        return project.url(of: asset)
    }

    func file(_ channel: String, _ name: String) -> URL { channels.appending(path: "\(channel)/\(name)") }
    func list(_ channel: String) -> [String] {
        ((try? String(contentsOf: file(channel, "head"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    // MARK: Other programs

    /// The studio's own `link send`, in the studio's own command line.
    func studio(_ tool: String, send path: URL, channel: String, id: String, extra: [String] = []) async throws {
        try await program(tool, ["link", "send", path.path, "--channel", channel, "--id", id] + extra)
    }

    @discardableResult
    func program(_ name: String, _ arguments: [String]) async throws -> String {
        let (text, code) = try await launch(name, arguments)
        guard code == 0 else { throw CommandError("test.program", "\(name) ended with \(code): \(text)") }
        return text
    }

    func launch(_ name: String, _ arguments: [String]) async throws -> (String, Int32) {
        let process = Process(), pipe = Pipe()
        process.executableURL = products.appending(path: name)
        process.arguments = arguments
        process.environment = ["STUDIO_LINK_ROOT": channels.path, "HOME": folder.path, "TMPDIR": folder.path]
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let text = String(decoding: try pipe.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        process.waitUntilExit()
        return (text, process.terminationStatus)
    }

    /// The stand-in for a game reads all that is there. One row of words for each result.
    func receive(_ channel: String) async throws -> [[String]] {
        try await launch("LinkTestReceiver", [channels.appending(path: channel).path]).0.split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
    }

    /// A game that has the channel open and reads nothing, until `body` ends.
    func whileOpen(_ channel: String, _ body: () async throws -> Void) async throws {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = products.appending(path: "LinkTestReceiver")
        process.arguments = [channels.appending(path: channel).path, "--hold"]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        defer { try? input.fileHandleForWriting.close(); process.waitUntilExit() }
        guard output.fileHandleForReading.availableData == Data("open\n".utf8) else { throw CommandError("test.program", "The receiver did not open \(channel).") }
        try await body()
    }
}
