import Foundation
import Testing
@testable import GTCore

/// Runs blocking work on its own thread. Blocking a Swift concurrency thread would stall every other suite.
func offThread<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { c in Thread.detachNewThread { c.resume(with: Result { try work() }) } }
}

/// A real worker program, built once per test run from the GTCore sources and a dummy runner.
enum JobHelper {
    static let built = Task { try await offThread(build) }

    @Sendable private static func build() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "gt-job-helper-\(getpid())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        atexit { try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appending(path: "gt-job-helper-\(getpid())")) }
        let main = folder.appending(path: "main.swift")
        try Data(source.utf8).write(to: main)
        let core = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/GTCore")
        let files = try ["Contract", "Project", "Jobs"].flatMap {
            try FileManager.default.contentsOfDirectory(at: core.appending(path: $0), includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        }
        let program = folder.appending(path: "helper"), log = folder.appending(path: "build.txt")
        try Data().write(to: log)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["swiftc", "-swift-version", "6", "-target", "arm64-apple-macos27.0", "-module-name", "JobHelper",
                             "-module-cache-path", folder.appending(path: "cache").path, "-o", program.path] + (files + [main]).map(\.path)
        process.standardError = try FileHandle(forWritingTo: log)
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CommandError("test.helper", String(decoding: try Data(contentsOf: log), as: UTF8.self).suffix(1500).description)
        }
        return program
    }

    private static let source = """
    import Foundation

    func now() -> Double { Date().timeIntervalSince1970 }
    let dummy = JobRunner(command: "dummy.run") { run in
        let input = run.request.input
        run.log("begin \\(now())")
        defer { run.log("end \\(now())") }
        if input["fail"]?.boolValue == true { throw CommandError("dummy.failed", "It failed on purpose.") }
        for i in 0..<(input["reports"]?.intValue ?? 0) { run.report(0.5, "step \\(i)", ["loss": .number(.nan), "step": .int(i)]) }
        let end = now() + (input["seconds"]?.doubleValue ?? 0)
        try Data("partial".utf8).write(to: run.output.appending(path: "partial"))
        while now() < end {
            if run.isStopping(), input["deaf"]?.boolValue != true { throw CancellationError() }
            run.report(0.5, "working", ["loss": 0.25])
            usleep(10_000)
        }
        if input["noFile"]?.boolValue == true { return JobResult(file: run.output.appending(path: "missing"), result: .null) }
        var text = input["text"]?.stringValue ?? "result"
        if let url = run.sources["material"] { text = try String(contentsOf: url, encoding: .utf8) + " used" }
        let file = run.output.appending(path: "made.dummy")
        try Data(text.utf8).write(to: file)
        if let place = input["moveTo"]?.stringValue {   // someone renames the project folder just now
            try FileManager.default.moveItem(at: URL(fileURLWithPath: run.output.path + "/../../../..").standardizedFileURL, to: URL(fileURLWithPath: place))
        }
        return JobResult(file: file, result: ["psnr": 30.5])
    }
    let arguments = CommandLine.arguments
    if arguments[1] == "worker" {
        exit(await Worker.run(jobFolder: URL(fileURLWithPath: arguments[2]), runners: [dummy]))
    }
    // create <project> <count>: makes jobs that wait for approval
    let center = JobCenter(projectRoot: URL(fileURLWithPath: arguments[2]), workerExecutable: URL(fileURLWithPath: arguments[0]))
    for _ in 0..<Int(arguments[3])! {
        let request = JobRequest(command: "dummy.run", input: [:], lane: .gpu, caller: .cli, sources: [], timeLimit: 5, diskEstimate: 0,
                                 resultName: "R", resultKind: "dummy", tool: "dummy")
        print(try await center.enqueue(request).id)
    }
    """
}

/// A temporary project with its own Mac-wide state folder.
final class JobBench: Sendable {
    let base: URL
    let root: URL
    let program: URL
    let environment: [String: String]
    let center: JobCenter

    init(program: URL? = nil, grace: Double = 30, sharing other: JobBench? = nil) async throws {
        if let program { self.program = program } else { self.program = try await JobHelper.built.value }
        base = FileManager.default.temporaryDirectory.appending(path: "gt-jobs-\(UUID().uuidString)", directoryHint: .isDirectory)
        root = base.appending(path: "My Game", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var environment = ProcessInfo.processInfo.environment
        environment["GAMETOOLS_STATE_DIR"] = (other?.base ?? base).appending(path: "state").path
        environment["GAMETOOLS_STOP_GRACE"] = String(grace)
        self.environment = environment
        center = JobCenter(projectRoot: root, workerExecutable: self.program, environment: environment)
    }
    deinit { try? FileManager.default.removeItem(at: base) }

    func newCenter(_ other: URL? = nil, worker: URL? = nil) -> JobCenter {
        JobCenter(projectRoot: other ?? root, workerExecutable: worker ?? program, environment: environment)
    }
    func folder(_ id: Int) throws -> JobFolder { try JobFolder(JobFolder.jobsRoot(root).appending(path: "\(id)")) }
    func log(_ id: Int) throws -> String { try String(contentsOf: folder(id).log, encoding: .utf8) }

    /// Kills only the worker this job started.
    func kill(_ id: Int) throws { Darwin.kill(try #require(try folder(id).worker?.pid), SIGKILL) }

    /// When the dummy ran, from its log.
    func span(_ id: Int) throws -> ClosedRange<Double> {
        let lines = try log(id).split(separator: "\n")
        func time(_ word: String) throws -> Double { try #require(lines.first { $0.hasPrefix(word) }?.split(separator: " ").last.flatMap { Double($0) }) }
        return try time("begin")...time("end")
    }

    @discardableResult
    func wait(_ id: Int, _ center: JobCenter? = nil, seconds: Double = 15, until test: (JobStatus) -> Bool = { $0.state.isFinished }) async throws -> JobStatus {
        let end = ContinuousClock.now + .seconds(seconds)
        while true {
            let status = try await (center ?? self.center).job(id)
            if test(status) { return status }
            guard ContinuousClock.now < end else { throw CommandError("test.timeout", "Job \(id) is still \(status.state): \(status.message)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

extension JobCenter {
    /// Asks and approves, as a person does.
    func start(_ request: JobRequest) async throws -> JobStatus {
        let job = try await enqueue(request)
        return job.state == .waitingForApproval ? try await approve(job.id) : job
    }
}

func dummyRequest(_ input: JSONValue = [:], lane: Lane = .gpu, caller: Caller = .hand, sources: [AssetSource] = [], timeLimit: Double = 30,
                  disk: Int = 0, name: String = "Brick") -> JobRequest {
    JobRequest(command: "dummy.run", input: input, lane: lane, caller: caller, sources: sources, timeLimit: timeLimit, diskEstimate: disk,
               resultName: name, resultKind: "dummy", tool: "dummy")
}

/// Just enough of a project to receive results.
actor FakeProject: ProjectAccess {
    enum Trouble { case none, beforeAdd, afterAdd }
    nonisolated let root: URL
    private var list: [Asset] = []
    private var trouble = Trouble.none
    init(_ root: URL) { self.root = root }

    func cause(_ trouble: Trouble) { self.trouble = trouble }
    func put(_ name: String, kind: String = "dummy") {
        list.append(Asset(id: UUID().uuidString, name: name, kind: kind, tool: "dummy", path: "Assets/\(name)", sha256: "", origin: nil))
    }

    func assets() -> [Asset] { list }
    func asset(_ reference: String) throws -> Asset {
        guard let asset = list.first(where: { $0.id == reference }) else { throw unused }
        return asset
    }
    func stagingFolder() throws -> URL {
        let url = root.appending(path: ".gametools/staging/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    func add(staged: URL, name: String, kind: String, tool: String, origin: Origin?, caller: Caller) throws -> Asset {
        if trouble == .beforeAdd { throw CommandError("disk.full", "No space.") }
        let path = "Assets/\(name).\(staged.pathExtension)", to = root.appending(path: path)
        if FileManager.default.fileExists(atPath: to.path) { throw CommandError("asset.exists", "Taken.") }
        try FileManager.default.createDirectory(at: root.appending(path: "Assets"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: staged, to: to)
        let asset = Asset(id: UUID().uuidString, name: name, kind: kind, tool: tool, path: path, sha256: try FileHash.sha256(of: to), origin: origin)
        list.append(asset)
        if trouble == .afterAdd { throw CommandError("test.crash", "Stopped right after the add.") }
        return asset
    }
    nonisolated func url(of asset: Asset) -> URL { root.appending(path: asset.path) }
    private nonisolated var unused: CommandError { CommandError("test.unused", "Not part of this fake.") }
    func state(of asset: Asset) throws -> AssetState { throw unused }
    nonisolated func isAllowed(_ asset: Asset) -> Bool { !asset.isLinked }
    func link(_ file: URL, name: String, kind: String, tool: String, origin: Origin?, caller: Caller) throws -> Asset { throw unused }
    func allowLink(_ id: String, file: URL, caller: Caller, dryRun: Bool) throws -> Asset { throw unused }
    func replace(_ id: String, staged: URL, origin: Origin?, caller: Caller) throws -> Asset { throw unused }
    func rename(_ id: String, to name: String, caller: Caller) throws -> Asset { throw unused }
    func remove(_ id: String, caller: Caller) throws { throw unused }
    func acceptOutsideChange(_ id: String, caller: Caller) throws -> Asset { throw unused }
    func history() -> [ProjectStep] { [] }
    func undo(by caller: Caller) throws -> String? { throw unused }
    func redo(by caller: Caller) throws -> String? { throw unused }
    func publishExport(staged: URL, profile: String, name: String) throws -> [OutputFile] { throw unused }
    func publishExport(_ items: [(staged: URL, name: String)], profile: String) throws -> [OutputFile] { throw unused }
}
