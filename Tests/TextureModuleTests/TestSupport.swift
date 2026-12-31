import Foundation
import GTCore
import NeuralTextureKit
import Synchronization
@testable import TextureModule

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

final class Bench: Sendable {
    let folder: URL
    let project: ProjectStore
    let jobs = WaitingJobs()
    let registry = CommandRegistry(modules: [TextureModule.self])

    init() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "gt-texture-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        project = try await ProjectStore.create(at: folder.appending(path: "Game", directoryHint: .isDirectory))
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    func answer(_ name: String, _ input: JSONValue, dryRun: Bool = false) async -> CommandAnswer {
        await registry.run(name, input: input, context: CommandContext(caller: .cli, project: project, jobs: jobs, dryRun: dryRun))
    }
    func ok(_ name: String, _ input: JSONValue, dryRun: Bool = false) async throws -> CommandAnswer {
        let a = await answer(name, input, dryRun: dryRun)
        if let e = a.error { throw e }
        return a
    }
    func files(_ path: String) -> [String] { (try? FileManager.default.subpathsOfDirectory(atPath: project.root.appending(path: path).path))?.sorted() ?? [] }

    /// A small material folder like Material Lab's: a manifest and four maps.
    @discardableResult
    func addMaterial(_ name: String = "Brick", size: Int = 64, roughnessSize: Int? = nil, settings: JSONValue = .object([:]), manifest: [String: JSONValue] = [:]) async throws -> Asset {
        let bundle = try await project.stagingFolder().appending(path: "\(name).pbrmaterial", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: false)
        var maps: [String: JSONValue] = [:]
        for (map, n) in [("albedo", size), ("normal", size), ("height", size), ("roughness", roughnessSize ?? size)] {
            var rgba = [Float](repeating: 1, count: n * n * 4)
            for y in 0..<n { for x in 0..<n {
                let u = Float(x) / Float(n) * 2 * .pi, v = Float(y) / Float(n) * 2 * .pi, i = (y * n + x) * 4
                let value: SIMD3<Float> = switch map {
                case "albedo": [0.5 + 0.3 * sin(u), 0.4 + 0.2 * cos(v), 0.3]
                case "normal": [0.5 + 0.2 * cos(u), 0.5 + 0.2 * sin(v), 0.95]
                default: SIMD3(repeating: 0.5 + 0.4 * sin(u + v))
                }
                rgba[i] = value.x; rgba[i + 1] = value.y; rgba[i + 2] = value.z
            } }
            try TextureImage.writePNG(rgba: rgba, width: n, height: n, to: bundle.appending(path: "\(map).png"), channels: map == "albedo" || map == "normal" ? 3 : 1)
            maps[map] = .object(["file": .string("\(map).png")])
        }
        try JSONValue.object(["bundle_kind": "pbr-material-bundle", "maps": .object(maps)].merging(manifest) { $1 }).data().write(to: bundle.appending(path: "manifest.json"))
        return try await project.add(staged: bundle, name: name, kind: "material", tool: "material", origin: Origin(command: "material.import", settings: settings), caller: .hand)
    }

    /// What the worker does with a request, without a second process.
    func work(_ request: JobRequest, seen: Reports = Reports(), stopAfter: Int = .max) async throws -> JobResult {
        var sources: [String: URL] = [:]
        for s in request.sources { sources[s.role] = project.url(of: try await project.asset(s.asset)) }
        let output = try await project.stagingFolder()
        return try await TextureModule.jobRunners[0].run(JobRun(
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
        return try await Task { try await TextureModule.jobRunners[0].run(run) }.value
    }

    /// Asks, trains and adds the result, as the job center would.
    func train(_ input: JSONValue) async throws -> (asset: Asset, result: JobResult) {
        _ = try await ok("texture.train", input)
        let request = try await jobs.asked.last!
        let result = try await work(request)
        let asset = try await project.add(staged: result.file, name: request.resultName, kind: request.resultKind, tool: request.tool,
                                          origin: Origin(command: request.command, settings: request.input, sources: request.sources), caller: .cli)
        return (asset, result)
    }
}

final class Reports: Sendable {
    private let all = Mutex<[(Double, JSONValue)]>([])
    func add(_ p: Double, _ m: JSONValue) { all.withLock { $0.append((p, m)) } }
    var count: Int { all.withLock { $0.count } }
    var progress: [Double] { all.withLock { $0.map(\.0) } }
    var losses: [Double] { all.withLock { $0.compactMap { $0.1["loss"]?.doubleValue } } }
}
