import Foundation
import Synchronization

/// The body of `gametools worker <job folder>`: one job, then exit. It never writes the project.
public enum Worker {
    static let diskFloor = 10_000_000_000

    /// 0 when the job is done, 1 otherwise.
    public static func run(jobFolder: URL, runners: [JobRunner]) async -> Int32 {
        let environment = ProcessInfo.processInfo.environment
        do {
            let folder = try JobFolder(jobFolder.standardizedFileURL)
            let inherited = environment[WorkerLaunch.lockVariable].flatMap(Int32.init).flatMap { FileLock.adopt($0, folder.lock) }
            unsetenv(WorkerLaunch.lockVariable)
            var lock = inherited
            if lock == nil { lock = try await FileLock.soon(folder.lock) }
            guard let lock else { throw CommandError("job.running", "Job \(folder.id) already has a worker.") }
            defer { lock.release() }
            let status = try folder.readStatus()
            guard status.state == .queued else { throw CommandError("job.notQueued", "Job \(folder.id) is \(status.state.rawValue), not queued.") }
            let approvals = try JobApprovals(environment)
            guard approvals.allows(folder.projectRoot, folder.id, status.request) else {
                throw CommandError("job.notApproved", "Nobody allowed job \(folder.id) to run here.", next: "Approve it in the Game Tools app.")
            }
            try folder.write(JobFolder.WorkerRecord(pid: getpid(), started: .now, lock: folder.lockNumber), to: "worker.json")
            approvals.forget(folder.projectRoot, folder.id, status.request)   // good for one start

            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Running a job")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            let grace = environment["GAMETOOLS_STOP_GRACE"].flatMap(Double.init) ?? 30
            let monitor = JobMonitor(folder: folder, lock: lock, status: status, grace: grace)
            monitor.start()
            defer { monitor.stop() }
            do {
                let result = try await work(folder, status.request, runners, environment, monitor)
                if monitor.reason == .canceled { throw CancellationError() }
                try await record(result, monitor, for: grace)
                try monitor.finish(result.result)
                return 0
            } catch {
                try monitor.finish(error)
                return 1
            }
        } catch {
            FileHandle.standardError.write(Data("worker: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    /// Hours of work may hang on this one small file, so it is tried for a while.
    private static func record(_ result: JobFolder.ResultRecord, _ monitor: JobMonitor, for seconds: Double) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        while true {
            do { return try monitor.folder.write(result, to: "result.json") } catch {
                guard .now < end, monitor.reason != .canceled else {
                    throw CommandError("job.notRecorded", "The run finished, but its result could not be recorded: \(error.localizedDescription)",
                                       next: "Its files are in \(monitor.folder.outputPath).")
                }
                monitor.say("Finished. Recording the result")
            }
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    private static func work(_ folder: JobFolder, _ request: JobRequest, _ runners: [JobRunner], _ environment: [String: String],
                             _ monitor: JobMonitor) async throws -> JobFolder.ResultRecord {
        guard let runner = runners.first(where: { $0.command == request.command }) else {
            throw CommandError("job.noRunner", "This version can't run \(request.command).")
        }
        monitor.say(request.lane == .gpu ? "Waiting for the GPU" : "Waiting for a free place")
        let state = try LaneLock.stateDirectory(environment)
        guard let place = try await LaneLock.acquire(request.lane, in: state, isStopping: { monitor.isStopping }) else {
            throw CancellationError()
        }
        defer { place.release() }

        monitor.say("Checking")
        let log: @Sendable (String) -> Void = { monitor.folder.appendLog($0) }
        let sources = try check(folder, request, LinkApprovals(environment), log: log)
        if monitor.isStopping { throw CancellationError() }

        let run = JobRun(request: request, sources: sources, output: folder.output, report: monitor.report,
                         log: log, isStopping: { monitor.isStopping })
        let task = Task { try await runner.run(run) }
        monitor.begin(timeLimit: request.timeLimit) { task.cancel() }
        let result = try await task.value
        monitor.runEnded()

        // The result must really be there, inside the output folder, which may have moved with the project.
        let now = monitor.folder.output, given = folder.output.path + "/"
        let made = result.file.path.hasPrefix(given) ? now.appending(path: String(result.file.path.dropFirst(given.count))) : result.file
        let base = now.resolvingSymlinksInPath().path + "/"
        let file = made.resolvingSymlinksInPath().path
        guard file.hasPrefix(base), FileManager.default.fileExists(atPath: file) else {
            throw CommandError("job.noResult", "The run ended without a result file.")
        }
        return JobFolder.ResultRecord(file: String(file.dropFirst(base.count)), result: result.result.finite)
    }

    // MARK: Checks before a run

    private static func check(_ folder: JobFolder, _ request: JobRequest, _ approvals: LinkApprovals, log: (String) -> Void) throws -> [String: URL] {
        guard try FileManager.default.contentsOfDirectory(atPath: folder.output.path).isEmpty else {
            throw CommandError("job.outputExists", "The output folder already has files.", next: "Ask for a new job.")
        }
        var disk = statfs()
        guard statfs(folder.url.path, &disk) == 0 else { throw CommandError("job.disk", "Free disk space could not be read.") }
        let free = Double(disk.f_bavail) * Double(disk.f_bsize)
        let needed = Double(diskFloor) + Double(request.diskEstimate)
        guard free >= needed else {
            throw CommandError("job.diskSpace", "This needs \(gigabytes(needed)) GB free, and \(gigabytes(free)) GB is free.",
                               next: "Free some space, then ask again.")
        }
        // 1 is normal, 2 a warning, 4 critical.
        var pressure: Int32 = 1, size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &size, nil, 0)
        guard pressure < 4 else {
            throw CommandError("job.memory", "This Mac is very low on memory.", next: "Close some apps, then ask again.")
        }
        if pressure > 1 { log("Memory is getting low.") }
        return try sources(folder, request, approvals)
    }

    private static func gigabytes(_ bytes: Double) -> String { String(format: "%.1f", bytes / 1_000_000_000) }

    /// Finds the source files through project.json, read only, and checks that they are what the request saw. project.json may have
    /// changed since, so a file outside the project needs a person's yes here too.
    private static func sources(_ folder: JobFolder, _ request: JobRequest, _ approvals: LinkApprovals) throws -> [String: URL] {
        if request.sources.isEmpty { return [:] }
        let project = try Manifest(Data(contentsOf: folder.projectRoot.appending(path: "project.json")))   // also checks the paths
        let root = try ProjectStore.realPath(folder.projectRoot)
        var result: [String: URL] = [:]
        for source in request.sources {
            guard let asset = project.assets[source.asset]?.asset else {
                throw CommandError("job.sourceMissing", "The \(source.role) is no longer in the project.")
            }
            let url = URL(fileURLWithPath: try approvals.path(of: asset, in: root))
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw CommandError("job.sourceMissing", "The file for the \(source.role) is missing: \(asset.path).")
            }
            guard try FileHash.sha256(of: url) == source.sha256 else {
                throw CommandError("job.sourceChanged", "The \(source.role) changed after this job was asked for.", next: "Ask for a new job.")
            }
            result[source.role] = url
        }
        return result
    }
}

/// Keeps status.json current and watches for a cancel or the time limit.
/// Calls from the runner only touch memory. A timer on its own queue does the file work.
final class JobMonitor: Sendable {
    enum Reason: Int { case none, canceled, timeLimit }

    private struct State {
        var status: JobStatus
        var changed = false
        var closed = false
        /// The runner has returned a result. From here on nothing deletes its files.
        var ended = false
        var deadline: SuspendingClock.Instant?     // time asleep doesn't count
        var stoppedAt: SuspendingClock.Instant?
        var cancelRunner: (@Sendable () -> Void)?
    }
    private struct Written { var status: SuspendingClock.Instant?; var event: SuspendingClock.Instant?; var last: JobStatus? }

    private let given: JobFolder
    private let lock: FileLock
    /// Looked up each time, because the project may move.
    var folder: JobFolder { given.now(lock) }
    private let grace: Double
    private let state: Mutex<State>
    private let written = Mutex(Written())
    private let stopping = Atomic<Int>(0)
    private let timer: any DispatchSourceTimer

    init(folder: JobFolder, lock: FileLock, status: JobStatus, grace: Double) {
        given = folder; self.lock = lock; self.grace = grace
        state = Mutex(State(status: status))
        timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "gametools.job", qos: .userInitiated))
    }

    var reason: Reason { Reason(rawValue: stopping.load(ordering: .relaxed)) ?? .none }
    var isStopping: Bool { stopping.load(ordering: .relaxed) != 0 }

    func start() {
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.schedule(deadline: .now(), repeating: .milliseconds(100), leeway: .milliseconds(10))
        timer.activate()
    }
    func stop() { timer.cancel() }

    func say(_ message: String) { state.withLock { $0.status.message = message; $0.changed = true } }

    var report: @Sendable (Double, String, JSONValue) -> Void {
        { [self] progress, message, metrics in
            state.withLock {
                if progress.isFinite { $0.status.progress = min(max(progress, 0), 1) }
                if $0.status.state != .stopping { $0.status.message = message }
                $0.status.metrics = metrics
                $0.changed = true
            }
        }
    }

    func begin(timeLimit: Double, cancelRunner: @escaping @Sendable () -> Void) {
        state.withLock {
            $0.status.state = .running
            $0.status.message = "Running"
            $0.deadline = .now + .seconds(min(timeLimit, 1e9))
            $0.cancelRunner = cancelRunner
            $0.changed = true
        }
        if isStopping { cancelRunner() }
        try? save(force: true)
    }

    /// The time limit is for the run, not for saving its result.
    func runEnded() { state.withLock { $0.ended = true; $0.deadline = nil } }

    private func tick() {
        let now = SuspendingClock.now
        if !isStopping {
            if folder.cancelRequested { requestStop(.canceled, now) }
            else if state.withLock({ $0.deadline.map { now >= $0 } ?? false }) { requestStop(.timeLimit, now) }
        } else if state.withLock({ $0.stoppedAt.map { now >= $0 + .seconds(grace) } ?? false }) {
            // The runner didn't listen. Ending the process is the only sure way to stop it.
            // Also when that can't be written: this process would go on holding the GPU.
            if (try? finish(CancellationError())) != false { _exit(1) }
        }
        try? save(force: false)
    }

    private func requestStop(_ reason: Reason, _ now: SuspendingClock.Instant) {
        stopping.store(reason.rawValue, ordering: .relaxed)
        let cancel = state.withLock {
            $0.stoppedAt = now
            $0.status.state = .stopping
            $0.status.message = reason == .canceled ? "Stopping" : "Stopping at the time limit"
            $0.changed = true
            return $0.cancelRunner
        }
        cancel?()
        try? save(force: true)
    }

    /// At most four status writes and one event a second, apart from changes of state.
    private func save(force: Bool) throws {
        try written.withLock { written in
            let now = SuspendingClock.now
            if !force, let last = written.status, now < last + .milliseconds(250) { return }
            guard var status = state.withLock({ state -> JobStatus? in
                guard state.changed, !state.closed else { return nil }
                state.changed = false
                return state.status
            }) else { return }
            status.metrics = status.metrics.finite
            try folder.write(status, durable: false)
            written.status = now
            if status.state != written.last?.state || written.event.map({ now >= $0 + .seconds(1) }) ?? true {
                folder.appendEvent(status)
                written.event = now
            }
            written.last = status
        }
    }

    /// The last write. false when the job was already closed.
    @discardableResult
    private func close(_ change: (inout JobStatus) -> Void) throws -> Bool {
        guard var status = state.withLock({ state -> JobStatus? in
            if state.closed { return nil }
            state.closed = true
            change(&state.status)
            return state.status
        }) else { return false }
        status.metrics = status.metrics.finite
        try written.withLock { _ in try folder.record(status) }   // waits for a save that is under way
        return true
    }

    /// The runner's own facts go under metrics.result.
    func finish(_ result: JSONValue) throws {
        try close {
            $0.state = .done; $0.progress = 1; $0.message = "Finished"
            if case .object(var metrics) = $0.metrics { metrics["result"] = result; $0.metrics = .object(metrics) }
        }
    }

    @discardableResult
    func finish(_ error: any Error) throws -> Bool {
        let reason = reason, folder = folder
        let ended = state.withLock { $0.ended }
        let closed = try close {
            switch reason {
            case .canceled:
                $0.state = .canceled
                $0.message = ended ? "Canceled. What it made is in \(folder.outputPath)" : "Canceled"
                return
            case .timeLimit:
                $0.error = CommandError("job.timeLimit", "The run was stopped at its time limit of \(Int($0.request.timeLimit.rounded(.up))) seconds.",
                                        next: $0.request.input["minutes"] != nil ? "Ask again with more minutes."
                                            : "This command sets its limit by itself. Ask for less, such as fewer steps or samples.", log: folder.logPath)
            case .none:
                let known = error as? CommandError
                $0.error = CommandError(known?.code ?? "job.failed", known?.message ?? error.localizedDescription, next: known?.next, log: folder.logPath)
            }
            $0.state = .failed
            $0.message = $0.error!.message
        }
        if closed {
            if reason == .none { folder.appendLog("Failed: \(error)") }
            // What was there before the run is not ours, and a finished result is never deleted.
            if state.withLock({ $0.cancelRunner != nil && !$0.ended }) { folder.clearOutput() }
        }
        return closed
    }
}
