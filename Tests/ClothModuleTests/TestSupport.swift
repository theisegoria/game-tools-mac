import Foundation
import GTCore
import ImageIO
import NeuralClothKit
import Synchronization
import Testing
@testable import ClothModule

/// Remembers what was asked and starts nothing.
actor WaitingJobs: JobAccess {
    private(set) var asked: [JobRequest] = []
    private var stopped: Set<Int> = []
    func stop(_ id: Int) { stopped.insert(id) }
    func enqueue(_ request: JobRequest) -> JobStatus {
        asked.append(request)
        return JobStatus(id: asked.count, request: request, state: .waitingForApproval, log: "")
    }
    func jobs() -> [JobStatus] { [] }
    func job(_ id: Int) throws -> JobStatus {
        guard asked.indices.contains(id - 1) else { throw CommandError("job.notFound", "") }
        return JobStatus(id: id, request: asked[id - 1], state: stopped.contains(id) ? .canceled : .waitingForApproval, log: ".gametools/jobs/\(id)/log.txt")
    }
    func cancel(_ id: Int) throws -> JobStatus { throw CommandError("job.notFound", "") }
    func approve(_ id: Int) throws -> JobStatus { throw CommandError("job.notFound", "") }
}

/// A real project in a temporary folder.
final class Bench: Sendable {
    let folder: URL
    let project: ProjectStore
    let jobs = WaitingJobs()
    let registry = CommandRegistry(modules: [ProjectModule.self, ClothModule.self])

    init() async throws {
        let temporary = FileManager.default.temporaryDirectory
        setenv("GAMETOOLS_STATE_DIR", temporary.appending(path: "gt-cloth-state-\(getpid())").path, 1)
        folder = temporary.appending(path: "gt-cloth-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        project = try await ProjectStore.create(at: folder.appending(path: "Game", directoryHint: .isDirectory), kinds: ClothModule.assetKinds)
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    func run(_ name: String, _ input: JSONValue, dry: Bool = false, jobs other: (any JobAccess)? = nil) async -> CommandAnswer {
        await registry.run(name, input: input, context: CommandContext(caller: .cli, project: project, jobs: other ?? jobs, dryRun: dry))
    }
    @discardableResult
    func ok(_ name: String, _ input: JSONValue, dry: Bool = false, jobs other: (any JobAccess)? = nil) async throws -> CommandAnswer {
        let a = await run(name, input, dry: dry, jobs: other)
        if let e = a.error { throw e }
        return a
    }
    func file(_ path: String) -> URL { project.root.appending(path: path) }
    func cloth(_ name: String) -> URL { file("Assets/\(name).nclothproject") }
    func set(_ cloth: String, _ setting: String, _ value: String) async throws {
        try await ok("cloth.set", ["cloth": .string(cloth), "setting": .string(setting), "value": .string(value)])
    }

    /// The tool's demo sleeve with a few triangles and a small network, as in the tool's own tests. A step takes a few milliseconds.
    @discardableResult
    func tiny(_ name: String = "Sleeve", staticSteps: Int = 4, dynamicSteps: Int = 3, change: (inout ClothProject) -> Void = { _ in }) async throws -> ClothProject {
        var cloth = DemoProject.make(segments: 4, rings: 6, seconds: 1)
        cloth.training.basisSize = 4; cloth.training.staticHidden = [8]; cloth.training.dynamicHidden = 8
        cloth.training.batchSize = 2; cloth.training.window = 3
        cloth.training.staticSteps = staticSteps; cloth.training.dynamicSteps = dynamicSteps
        change(&cloth)
        let source = folder.appending(path: "\(name).nclothproject")
        try cloth.save(to: source)
        try await ok("cloth.create", ["name": .string(name), "from": .string(source.path)])
        return cloth
    }

    /// What the worker does with a request, without a second process. The folders are where the job center has them.
    func work(_ request: JobRequest, job number: Int = 1, seen: Reports = Reports(), stopAfter: Int = .max, readOnly: Bool = false) async throws -> JobResult {
        var sources: [String: URL] = [:]
        for s in request.sources { sources[s.role] = project.url(of: try await project.asset(s.asset)) }
        let job = file(".gametools/jobs/\(number)"), output = job.appending(path: "output")
        if FileManager.default.fileExists(atPath: job.path) { try FileManager.default.removeItem(at: job) }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        if readOnly { try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: job.path) }
        defer { if readOnly { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: job.path) } }
        return try await ClothModule.jobRunners[0].run(JobRun(
            request: request, sources: sources, output: output, report: { p, m, x in seen.add(p, m, x) }, log: { seen.log($0) }, isStopping: { seen.count > stopAfter }))
    }

    /// The same, but disturbed once `main` is there: a stop that comes late, or something that stands where a file of `blocked` should go.
    func work(_ request: JobRequest, once main: String, stop: Bool = false, blocked: [String] = []) async throws -> JobResult {
        var sources: [String: URL] = [:]
        for s in request.sources { sources[s.role] = project.url(of: try await project.asset(s.asset)) }
        let output = file(".gametools/jobs/1/output")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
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
        return try await Task { try await ClothModule.jobRunners[0].run(run) }.value
    }

    /// Asks, trains and adds the result, as the job center would.
    @discardableResult
    func train(_ input: JSONValue, seen: Reports = Reports()) async throws -> (asset: Asset, url: URL, result: JSONValue) {
        try await ok("cloth.train", input)
        let number = await jobs.asked.count, request = try #require(await jobs.asked.last), result = try await work(request, job: number, seen: seen)
        let staged = try await project.stagingFolder().appending(path: result.file.lastPathComponent)
        try FileManager.default.copyItem(at: result.file, to: staged)
        let asset = try await project.add(staged: staged, name: request.resultName, kind: request.resultKind, tool: request.tool,
                                          origin: Origin(command: request.command, settings: request.input, sources: request.sources), caller: .cli)
        return (asset, project.url(of: asset), result.result)
    }
}

final class Reports: Sendable {
    struct Report { let progress: Double, message: String, metrics: JSONValue }
    private let all = Mutex<[Report]>([]), text = Mutex("")
    func add(_ p: Double, _ m: String, _ x: JSONValue) { all.withLock { $0.append(Report(progress: p, message: m, metrics: x)) } }
    func log(_ line: String) { text.withLock { $0 += line + "\n" } }
    var count: Int { all.withLock { $0.count } }
    var list: [Report] { all.withLock { $0 } }
    var log: String { text.withLock { $0 } }
}

func tree(_ folder: URL) throws -> [String] { try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted() }

final class Marker {}
let products = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent()
let toolFolder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../Neural Cloth Studio").standardizedFileURL

/// Runs the tool's own command line, which the build puts beside the tests.
@discardableResult
func tool(_ arguments: [String]) throws -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = products.appending(path: "neural-cloth")
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let text = String(decoding: try pipe.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CommandError("test.tool", text) }
    return text
}

/// The files that differ between two files or folders.
func differences(_ a: URL, _ b: URL) throws -> [String] {
    var folder: ObjCBool = false
    guard FileManager.default.fileExists(atPath: b.path, isDirectory: &folder), folder.boolValue else {
        return try Data(contentsOf: a) == Data(contentsOf: b) ? [] : [a.lastPathComponent]
    }
    let files = try tree(b)
    guard try tree(a) == files, !files.isEmpty else { return ["\(try tree(a)) \(files)"] }
    return try files.filter { name in
        var inner: ObjCBool = false
        _ = FileManager.default.fileExists(atPath: b.appending(path: name).path, isDirectory: &inner)
        return try !inner.boolValue && Data(contentsOf: a.appending(path: name)) != Data(contentsOf: b.appending(path: name))
    }
}

/// The numbers in a .nclothmodel, which follow its JSON header.
func weights(_ url: URL) throws -> [Float] {
    let data = try Data(contentsOf: url), start = 12 + Int(data.subdata(in: 8..<12).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
    var values = [Float](repeating: 0, count: (data.count - start) / 4)
    _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0, from: start..<start + $0.count) }
    return values
}
/// The largest difference. The GPU rounds a little differently each time, also in the tool: two equal runs of 45 steps differ by about 1e-6.
func distance(_ a: URL, _ b: URL) throws -> Float {
    let x = try weights(a), y = try weights(b)
    try #require(x.count == y.count && !x.isEmpty && x.allSatisfy(\.isFinite))
    return zip(x, y).map { abs($0 - $1) }.max()!
}

/// How many different colors a square PNG has.
func colors(_ url: URL, side: Int) throws -> Int {
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(image.width == side && image.height == side)
    let data = try #require(image.dataProvider?.data as Data?), step = image.bitsPerPixel / 8
    var seen = Set<Data>()
    for y in 0..<side { for x in 0..<side { let at = y * image.bytesPerRow + x * step; seen.insert(data[at..<at + 3]) } }
    return seen.count
}

/// Set GT_PICTURE_DIR to look at the pictures.
func keep(_ url: URL, _ name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["GT_PICTURE_DIR"] else { return }
    try Data(contentsOf: url).write(to: URL(fileURLWithPath: folder).appending(path: "cloth-\(name).png"))
}
