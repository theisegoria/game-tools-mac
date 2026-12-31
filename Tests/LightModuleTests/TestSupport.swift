import Foundation
import GTCore
import NeuralLightStudioKit
import Synchronization
@testable import LightModule

let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../../Neural Light Studio/Examples").standardizedFileURL

/// Remembers what was asked and starts nothing.
actor WaitingJobs: JobAccess {
    private(set) var asked: [JobRequest] = []
    func enqueue(_ request: JobRequest) -> JobStatus {
        asked.append(request)
        return JobStatus(id: asked.count, request: request, state: .waitingForApproval, log: "")
    }
    func jobs() -> [JobStatus] { [] }
    func job(_ id: Int) throws -> JobStatus { throw CommandError("job.notFound", "") }
    func cancel(_ id: Int) throws -> JobStatus { throw CommandError("job.notFound", "") }
    func approve(_ id: Int) throws -> JobStatus { throw CommandError("job.notFound", "") }
}

/// A real project in a temporary folder.
final class Bench: Sendable {
    let folder: URL
    let project: ProjectStore
    let jobs = WaitingJobs()
    let registry = CommandRegistry(modules: [ProjectModule.self, LightModule.self])

    init() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "gt-light-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The suite runs one test at a time, so each can have its own.
        setenv("GAMETOOLS_STATE_DIR", folder.appending(path: "state").path, 1)
        project = try await ProjectStore.create(at: folder.appending(path: "Game", directoryHint: .isDirectory))
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    func run(_ name: String, _ input: JSONValue, dry: Bool = false, jobs other: (any JobAccess)? = nil) async -> CommandAnswer {
        await registry.run(name, input: input, context: CommandContext(caller: .cli, project: project, jobs: other ?? jobs, dryRun: dry))
    }
    func ok(_ name: String, _ input: JSONValue, dry: Bool = false) async throws -> CommandAnswer {
        let a = await run(name, input, dry: dry)
        if let e = a.error { throw e }
        return a
    }
    func file(_ path: String) -> URL { project.root.appending(path: path) }

    /// A project whose bake takes a second or two: few rays, a coarse grid, two epochs.
    @discardableResult
    func small(_ name: String = "Room", from: String? = nil) async throws -> Project {
        var input: [String: JSONValue] = ["name": .string(name)]
        if let from { input["from"] = .string(examples.appending(path: from).path) }
        _ = try await ok("light.create", .object(input))
        for (setting, value) in [("rays", "8"), ("level", "2"), ("epochs", "2")] {
            _ = try await ok("light.set", ["light": .string(name), "setting": .string(setting), "value": .string(value)])
        }
        return try LightFile(file("Assets/\(name).nlightproject")).project
    }

    /// What the worker does with a request, without a second process.
    func work(_ request: JobRequest, seen: Reports = Reports(), stopAfter: Int = .max) async throws -> JobResult {
        var sources: [String: URL] = [:]
        for s in request.sources { sources[s.role] = project.url(of: try await project.asset(s.asset)) }
        let output = try await project.stagingFolder()
        return try await LightModule.jobRunners[0].run(JobRun(
            request: request, sources: sources, output: output, report: { p, _, m in seen.add(p, m) }, log: { _ in }, isStopping: { seen.count > stopAfter }))
    }

    /// The same, but disturbed once `main` is there: a stop that comes late, or something that stands where a file of `blocked` should go.
    func work(_ request: JobRequest, once main: String, stop: Bool = false, blocked: [String] = []) async throws -> JobResult {
        var sources: [String: URL] = [:]
        for s in request.sources { sources[s.role] = project.url(of: try await project.asset(s.asset)) }
        let output = try await project.stagingFolder()
        let done = Mutex(false)
        let disturb: @Sendable () -> Bool = {
            guard FileManager.default.fileExists(atPath: output.appending(path: main).path) else { return false }
            done.withLock { done in
                for path in blocked where !done { try? FileManager.default.createDirectory(at: output.appending(path: "\(path)/In the way"), withIntermediateDirectories: true) }
                done = true
            }
            if stop { withUnsafeCurrentTask { $0?.cancel() } }   // as the worker does
            return stop
        }
        let run = JobRun(request: request, sources: sources, output: output, report: { _, _, _ in _ = disturb() }, log: { _ in }, isStopping: disturb)
        return try await Task { try await LightModule.jobRunners[0].run(run) }.value
    }

    /// Asks, bakes and adds the result, as the job center would.
    func bake(_ input: JSONValue, seen: Reports = Reports()) async throws -> (asset: Asset, url: URL) {
        _ = try await ok("light.bake", input)
        let request = try await jobs.asked.last!
        let result = try await work(request, seen: seen)
        let asset = try await project.add(staged: result.file, name: request.resultName, kind: request.resultKind, tool: request.tool,
                                          origin: Origin(command: request.command, settings: request.input, sources: request.sources), caller: .cli)
        return (asset, project.url(of: asset))
    }
}

final class Reports: Sendable {
    private let all = Mutex<[(Double, JSONValue)]>([])
    func add(_ p: Double, _ m: JSONValue) { all.withLock { $0.append((p, m)) } }
    var count: Int { all.withLock { $0.count } }
    var progress: [Double] { all.withLock { $0.map(\.0) } }
    var losses: [Double] { all.withLock { $0.compactMap { $0.1["loss"]?.doubleValue } } }
}

func tree(_ folder: URL) throws -> [String] { try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted() }
