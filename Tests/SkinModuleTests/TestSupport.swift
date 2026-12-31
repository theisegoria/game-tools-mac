import Foundation
import GTCore
import NeuralSkinStudioKit
import Synchronization
@testable import SkinModule

let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../../Neural Skin Studio/Examples").standardizedFileURL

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
    let registry = CommandRegistry(modules: [ProjectModule.self, SkinModule.self])

    init() async throws {
        let temporary = FileManager.default.temporaryDirectory
        setenv("GAMETOOLS_STATE_DIR", temporary.appending(path: "gt-skin-state-\(getpid())").path, 1)
        folder = temporary.appending(path: "gt-skin-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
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

    /// The sample arm with settings that train in about a second: large cells and one iteration.
    @discardableResult
    func small(_ name: String = "Arm", from: String? = nil, mesh: URL? = nil) async throws -> Project {
        var input: [String: JSONValue] = ["name": .string(name)]
        if let from { input["from"] = .string(examples.appending(path: from).path) }
        if let mesh { input["mesh"] = .string(mesh.path) }
        _ = try await ok("skin.create", .object(input))
        for (setting, value) in [("cell", "15"), ("iterations", "1")] {
            _ = try await ok("skin.set", ["skin": .string(name), "setting": .string(setting), "value": .string(value)])
        }
        return try SkinFile(file("Assets/\(name).nskinproject")).project
    }

    /// What the worker does with a request, without a second process.
    func work(_ request: JobRequest, seen: Reports = Reports(), stopAfter: Int = .max) async throws -> JobResult {
        var sources: [String: URL] = [:]
        for s in request.sources { sources[s.role] = project.url(of: try await project.asset(s.asset)) }
        let output = try await project.stagingFolder()
        return try await SkinModule.jobRunners[0].run(JobRun(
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
        return try await Task { try await SkinModule.jobRunners[0].run(run) }.value
    }

    /// Asks, trains and adds the result, as the job center would.
    func train(_ input: JSONValue, seen: Reports = Reports()) async throws -> (asset: Asset, url: URL) {
        _ = try await ok("skin.train", input)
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
    var samples: Int { all.withLock { $0.count { $0.1 != .object([:]) } } }
}

func tree(_ folder: URL) throws -> [String] { try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted() }

/// Runs the tool's own command line, which the build puts beside the tests.
@discardableResult
func tool(_ arguments: [String]) throws -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appending(path: "neural-skin")
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let text = String(decoding: try pipe.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CommandError("test.tool", text) }
    return text
}

final class Marker {}

/// A closed square column of 0.4 m with three joints along it. Joint 1 is in the middle.
func column(in folder: URL) throws -> URL {
    let rings = 9
    var points = Data(), joints = Data(), weights = Data(), corners = Data()
    func add(_ v: [Float]) -> Data { v.withUnsafeBytes { Data($0) } }
    for ring in 0..<rings {
        let y = 0.4 * Float(ring) / Float(rings - 1), w = min(1, max(0, (y - 0.14) / 0.12))
        for (x, z) in [(-1, -1), (1, -1), (1, 1), (-1, 1)] as [(Float, Float)] {
            points += add([0.04 * x, y, 0.04 * z])
            joints += [0, 1, 0, 0]
            weights += add([1 - w, w, 0, 0])
        }
    }
    func face(_ list: [Int]) { for i in list { withUnsafeBytes(of: UInt16(i).littleEndian) { corners += $0 } } }
    for ring in 1..<rings {
        for side in 0..<4 {
            let a = (ring - 1) * 4 + side, b = (ring - 1) * 4 + (side + 1) % 4
            face([a, a + 4, b + 4, a, b + 4, b])
        }
    }
    let top = (rings - 1) * 4
    face([0, 1, 2, 0, 2, 3, top, top + 2, top + 1, top, top + 3, top + 2])
    let data = points + joints + weights + corners, n = rings * 4
    let text = """
    {"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0,3]}],
     "nodes":[{"name":"Upper","children":[1]},{"name":"Lower","translation":[0,0.2,0],"children":[2]},{"name":"End","translation":[0,0.2,0]},{"mesh":0,"skin":0}],
     "skins":[{"joints":[0,1,2]}],
     "buffers":[{"byteLength":\(data.count),"uri":"data:application/octet-stream;base64,\(data.base64EncodedString())"}],
     "bufferViews":[{"buffer":0,"byteLength":\(n * 12)},{"buffer":0,"byteOffset":\(n * 12),"byteLength":\(n * 4)},
                    {"buffer":0,"byteOffset":\(n * 16),"byteLength":\(n * 16)},{"buffer":0,"byteOffset":\(n * 32),"byteLength":\(corners.count)}],
     "accessors":[{"bufferView":0,"type":"VEC3","count":\(n),"componentType":5126,"min":[-0.04,0,-0.04],"max":[0.04,0.4,0.04]},
                  {"bufferView":1,"type":"VEC4","count":\(n),"componentType":5121},{"bufferView":2,"type":"VEC4","count":\(n),"componentType":5126},
                  {"bufferView":3,"type":"SCALAR","count":\(corners.count / 2),"componentType":5123}],
     "meshes":[{"primitives":[{"attributes":{"POSITION":0,"JOINTS_0":1,"WEIGHTS_0":2},"indices":3}]}]}
    """
    let url = folder.appending(path: "Column.gltf")
    try Data(text.utf8).write(to: url)
    return url
}
