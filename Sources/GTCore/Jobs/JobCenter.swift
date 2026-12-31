import Foundation

/// Creates jobs, starts their workers, and adds finished results to the project.
/// Everything lives on disk, so several of these can look at one project, and quitting loses nothing.
public actor JobCenter: ReplacingJobs {
    private let root: URL
    private let workerExecutable: URL
    private let environment: [String: String]
    private var allowedGPUSeconds: Double = 0
    private var children: [pid_t] = []

    public init(projectRoot: URL, workerExecutable: URL) {
        self.init(projectRoot: projectRoot, workerExecutable: workerExecutable, environment: ProcessInfo.processInfo.environment)
    }

    init(projectRoot: URL, workerExecutable: URL, environment: [String: String]) {
        root = projectRoot.standardizedFileURL
        self.workerExecutable = workerExecutable
        self.environment = environment
    }

    /// Later GPU requests with a time limit up to this start without asking, until this object goes away. 0 asks again.
    public func allowGPURuns(upTo seconds: Double) { allowedGPUSeconds = seconds }

    // MARK: JobAccess

    public func enqueue(_ request: JobRequest) async throws -> JobStatus { try enqueue(request, nil) }

    public func enqueue(_ request: JobRequest, replacing: JobReplacement) async throws -> JobStatus { try enqueue(request, replacing) }

    public func replacement(of job: Int) async -> JobReplacement? { try? folder(job).replacement }

    private func enqueue(_ request: JobRequest, _ replacing: JobReplacement?) throws -> JobStatus {
        try check(request)
        let asks = request.lane == .gpu && request.timeLimit > allowedGPUSeconds
        let folder = try create(request, state: asks ? .waitingForApproval : .queued, replacing)
        return try refresh(folder)
    }

    public func jobs() async throws -> [JobStatus] {
        reap()
        return try numbers().compactMap { number in
            // One damaged folder must not hide the other jobs.
            try? refresh(folder(number))
        }
    }

    public func job(_ id: Int) async throws -> JobStatus {
        reap()
        return try refresh(folder(id))
    }

    public func cancel(_ id: Int) async throws -> JobStatus {
        let folder = try folder(id)
        let status = try refresh(folder)
        if status.state.isFinished { return status }
        try folder.requestCancel()
        return try refresh(folder)
    }

    public func approve(_ id: Int) async throws -> JobStatus { try await approve(id, only: nil) }

    /// Approves the job only if it is still this request. Nothing can change between the check and the approval.
    public func approve(_ id: Int, expecting request: JobRequest) async throws -> JobStatus { try await approve(id, only: request) }

    private func approve(_ id: Int, only expected: JobRequest?) async throws -> JobStatus {
        let folder = try folder(id)
        guard let lock = try await FileLock.soon(folder.lock) else { return try refresh(folder) }
        defer { lock.release() }
        var status = try folder.readStatus()
        if let expected, expected != status.request {
            throw CommandError("job.changed", "Job \(id) changed in the meantime, so nothing was approved.", next: "Open it again.")
        }
        guard status.state == .waitingForApproval else {
            if status.state.isFinished {
                throw CommandError("job.finished", "Job \(id) is already \(status.state.rawValue).", next: "Ask for a new job.")
            }
            return status   // approved twice
        }
        if !folder.cancelRequested {
            try JobApprovals(environment).allow(root, id, status.request)
            try folder.write(JobFolder.LaunchRecord(count: 0), to: "launch.json")
            status.state = .queued
            status.message = "Approved"
            try folder.record(status)
        }
        return try resolve(folder, holding: lock)
    }

    // MARK: Adding results

    /// Adds each finished result to the project exactly once. Safe to repeat, also after a crash.
    /// A result that can't be added stays in its job folder and is tried again next time.
    public func settle(into project: any ProjectAccess) async throws -> [Asset] {
        reap()
        var added: [Asset] = []
        var firstError: (any Error)?
        for number in try numbers() {
            guard let folder = try? folder(number), let seen = try? refresh(folder), seen.state == .done, seen.asset == nil,
                  // A worker reports "done" just before it exits and frees the lock, so give it a moment.
                  let lock = try await FileLock.soon(folder.lock) else { continue }
            defer { lock.release() }
            guard var status = try? folder.readStatus(), status.state == .done, status.asset == nil else { continue }
            do {
                let (asset, replaced) = try await add(folder, status, to: project)
                status.asset = asset.id
                status.error = nil
                status.message = replaced ? "Rebuilt \(asset.name)"
                    : folder.replacement != nil ? "The asset to rebuild was changed or removed meanwhile, so this was added as \(asset.name)"
                    : asset.name == status.request.resultName ? "Added \(asset.name)"
                    : "The name \(status.request.resultName) was taken, so this was added as \(asset.name)"
                try folder.record(status)
                folder.clearOutput()   // the project has its own copy now
                added.append(asset)
            } catch {
                firstError = firstError ?? error
                let cause = error as? CommandError
                status.error = CommandError(cause?.code ?? "job.notAdded", "The result is finished but could not be added: \(error.localizedDescription)",
                                            next: cause?.next, log: folder.logPath)
                status.message = "Finished, but not added to the project"
                try? folder.write(status)
            }
        }
        if added.isEmpty, let firstError { throw firstError }
        return added
    }

    private func add(_ folder: JobFolder, _ status: JobStatus, to project: any ProjectAccess) async throws -> (asset: Asset, replaced: Bool) {
        guard let result = folder.result else { throw CommandError("job.noResult", "Job \(folder.id) has no result file.") }
        let request = status.request
        let origin = Origin(command: request.command, settings: request.input, sources: request.sources)
        guard ProjectPath.isPlain(result.file), try ProjectPath.hasNoLinks(root: folder.url.path, "output/" + result.file) else {
            throw CommandError("job.badResult", "Job \(folder.id) names a result outside its own folder.", next: "Ask for a new job.")
        }
        let file = folder.output.appending(path: result.file)

        // Once it was decided to add it, it stays so, also after a crash.
        if let old = folder.replacement, folder.settle == nil, let asset = try await replace(old, with: file, origin, request, in: project) { return (asset, true) }

        // A crash may have come after the add. Then a new asset with this origin is already there.
        if let record = folder.settle {
            let before = Set(record.before)
            let claimed = Set(try numbers().compactMap { try? self.folder($0).readStatus().asset })
            let wanted = try JSONValue(encoding: origin).data()
            let candidates = await project.assets().filter {
                !before.contains($0.id) && !claimed.contains($0.id) && $0.kind == request.resultKind && $0.tool == request.tool
                    && (try? $0.origin.map { try JSONValue(encoding: $0).data() }) == wanted
            }
            if let match = candidates.first(where: { $0.name == record.name }) { return (match, false) }
            if !candidates.isEmpty, let hash = try? FileHash.sha256(of: file), let match = candidates.first(where: { $0.sha256 == hash }) {
                return (match, false)   // renamed since
            }
        }

        let assets = await project.assets()
        let taken = Set(assets.filter { $0.kind == request.resultKind }.map { $0.name.lowercased() })
        var staged: URL?
        for number in 1...1000 {
            let name = number == 1 ? request.resultName : "\(request.resultName) \(number)"
            if taken.contains(name.lowercased()) { continue }
            // A copy, so the result survives until the job is marked. On APFS it takes no extra space.
            if staged == nil || !FileManager.default.fileExists(atPath: staged!.path) {
                staged = try await project.stagingFolder().appending(path: file.lastPathComponent)
                try FileManager.default.copyItem(at: file, to: staged!)
            }
            try folder.write(JobFolder.SettleRecord(name: name, before: assets.map(\.id)), to: "settle.json")
            do {
                return (try await project.add(staged: staged!, name: name, kind: request.resultKind, tool: request.tool,
                                              origin: origin, caller: request.caller), false)
            } catch let error as CommandError where error.code == "asset.exists" { continue }
        }
        throw CommandError("asset.exists", "No free name was found for \(request.resultName).", next: "Rename or remove an older one.")
    }

    /// Puts the result in the old content's place. nil when that is no longer what it was, and then the result becomes a new asset.
    private func replace(_ old: JobReplacement, with file: URL, _ origin: Origin, _ request: JobRequest, in project: any ProjectAccess) async throws -> Asset? {
        guard let project = project as? any ReplacingProject, let now = await project.assets().first(where: { $0.id == old.asset }), !now.isLinked,
              now.kind == request.resultKind, now.tool == request.tool,
              (now.path as NSString).pathExtension.lowercased() == file.pathExtension.lowercased() else { return nil }
        // A crash may have come after the step.
        if now.sha256 != old.sha256 {
            guard try now.origin.map({ try JSONValue(encoding: $0).data() }) == JSONValue(encoding: origin).data(), try FileHash.sha256(of: file) == now.sha256 else { return nil }
            return now
        }
        // A copy, so the result survives until the job is marked.
        let folder = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let staged = folder.appending(path: file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: staged)
        do {
            return try await project.replace(old.asset, ifStill: old.sha256, staged: staged, origin: origin, caller: request.caller)
        } catch let error as CommandError where ["asset.changedMeanwhile", "asset.changedOutside", "asset.missing", "asset.notFound", "asset.linked"].contains(error.code) {
            return nil
        }
    }

    // MARK: State

    /// Reads a job, and repairs it when its worker is gone.
    private func refresh(_ folder: JobFolder) throws -> JobStatus {
        var status = try folder.readStatus()
        if status.state.isFinished || (status.state == .waitingForApproval && !folder.cancelRequested) { return status }
        if let lock = try FileLock.attempt(folder.lock) {
            defer { lock.release() }
            return try resolve(folder, holding: lock)
        }
        // The worker is alive. It may not have seen a cancel yet.
        status = try folder.readStatus()
        if !status.state.isFinished, folder.cancelRequested { status.state = .stopping }
        return status
    }

    /// Call with the job's lock, which means it has no worker.
    private func resolve(_ folder: JobFolder, holding lock: FileLock) throws -> JobStatus {
        var status = try folder.readStatus()
        if status.state.isFinished { return status }
        if let result = folder.result {   // the worker died after its last step
            if case .object(var metrics) = status.metrics { metrics["result"] = result.result; status.metrics = .object(metrics) }
            status.state = .done; status.progress = 1; status.message = "Finished"
        } else if folder.cancelRequested {
            status.state = .canceled; status.message = "Canceled"
        } else if status.state == .waitingForApproval {
            return status
        } else if status.state == .queued, folder.worker == nil || folder.isWorkerElsewhere {
            // The project alone can't say that this may run: it may be a copy, or come from someone else.
            // A copy made while the worker waited for its turn has no worker of its own, and nothing was begun, so a person is asked again.
            folder.forgetWorker()
            guard try JobApprovals(environment).allows(root, folder.id, status.request) else {
                status.state = .waitingForApproval; status.message = "Waiting for approval"
                try folder.record(status)
                return status
            }
            // Not started yet, or this Mac stopped just before. A worker that dies at once gets one more try.
            guard folder.launches < 2 else {
                return try fail(folder, status, CommandError("job.cannotStart", "The worker stopped before it began.",
                                                            next: "Read the log.", log: folder.logPath))
            }
            try folder.write(JobFolder.LaunchRecord(count: folder.launches + 1), to: "launch.json")
            do {
                children.append(try WorkerLaunch.start(workerExecutable, folder: folder, lock: lock, environment: workerEnvironment()))
                return status
            } catch let error as CommandError {
                return try fail(folder, status, error)
            }
        } else {
            // Its files stay: it may have been finished, and only unable to say so.
            return try fail(folder, status, CommandError("job.workerDied", "The worker stopped unexpectedly.",
                                                        next: "Read the log, then ask for a new job." + (folder.hasOutput ? " What it made is still in \(folder.outputPath)." : ""),
                                                        log: folder.logPath))
        }
        try folder.record(status)
        try? JobApprovals(environment).forget(root, folder.id, status.request)
        return status
    }

    private func fail(_ folder: JobFolder, _ old: JobStatus, _ error: CommandError) throws -> JobStatus {
        var status = old
        status.state = .failed; status.error = error; status.message = error.message
        try folder.record(status)
        try? JobApprovals(environment).forget(root, folder.id, status.request)
        return status
    }

    private func workerEnvironment() throws -> [String: String] {
        var result = environment
        result["GAMETOOLS_STATE_DIR"] = try LaneLock.stateDirectory(environment).path
        return result
    }

    /// Collects finished workers, so they don't stay in the process list.
    private func reap() {
        children.removeAll { var code: Int32 = 0; return waitpid($0, &code, WNOHANG) != 0 }
    }

    // MARK: Folders

    private func numbers() throws -> [Int] {
        let path = JobFolder.jobsRoot(root).path
        guard FileManager.default.fileExists(atPath: path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: path).compactMap(Int.init).filter { $0 > 0 }.sorted()
    }

    private func folder(_ id: Int) throws -> JobFolder {
        let url = JobFolder.jobsRoot(root).appending(path: String(id), directoryHint: .isDirectory)
        guard id > 0, try Disk.item(url.path)?.isFolder == true else {   // a link would lead out of the project
            throw CommandError("job.notFound", "There is no job \(id).", next: "List the jobs to see their numbers.")
        }
        return try JobFolder(url)
    }

    private func check(_ request: JobRequest) throws {
        guard request.timeLimit > 0, request.timeLimit <= 31_536_000 else {
            throw CommandError("usage.timeLimit", "The time limit must be more than 0 seconds and at most a year.")
        }
        guard request.diskEstimate >= 0 else { throw CommandError("usage.diskEstimate", "The disk estimate can't be negative.") }
        guard !request.resultName.isEmpty else { throw CommandError("usage.resultName", "The result needs a name.") }
        // The project checks the name only when the run is over. The second check leaves room for a number and a file extension.
        _ = try ProjectPath.cleanName(request.resultName)
        _ = try ProjectPath.cleanName(request.resultName + " 1000", extension: "abcdefghijklmnopqrst")
        guard Set(request.sources.map(\.role)).count == request.sources.count else {
            throw CommandError("usage.sources", "Two sources have the same role.")
        }
    }

    /// The folder is filled under another name, then renamed, so nobody sees a half-made job.
    private func create(_ request: JobRequest, state: JobState, _ replacing: JobReplacement?) throws -> JobFolder {
        let files = FileManager.default
        let jobs = JobFolder.jobsRoot(root)
        try files.createDirectory(at: jobs, withIntermediateDirectories: true)
        let lock = try FileLock.wait(jobs.appending(path: "number.lock"))
        defer { lock.release() }

        // The counter keeps numbers unique even after a folder is deleted.
        let counter = jobs.appending(path: "last-number")
        let last = (try? String(contentsOf: counter, encoding: .utf8)).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        let id = max(last, try numbers().last ?? 0) + 1
        try JobFolder.replace(counter, with: Data("\(id)\n".utf8), durable: true)

        let draft = jobs.appending(path: ".new", directoryHint: .isDirectory)
        if files.fileExists(atPath: draft.path) { try files.removeItem(at: draft) }   // left by a crash
        try files.createDirectory(at: draft.appending(path: "output"), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        try JobFolder.replace(draft.appending(path: "request.json"), with: encoder.encode(request), durable: true)
        if let replacing { try JobFolder.replace(draft.appending(path: JobFolder.replacementFile), with: encoder.encode(replacing), durable: true) }
        let status = JobStatus(id: id, request: request, state: state,
                               message: state == .queued ? "Waiting to start" : "Waiting for approval", log: JobFolder.logPath(id))
        try JobFolder.replace(draft.appending(path: "status.json"), with: encoder.encode(status), durable: true)
        try Data().write(to: draft.appending(path: "log.txt"))
        // Before anyone can see the job, and with the request as it will be read back.
        if state == .queued {
            let stored = try JSONDecoder().decode(JobStatus.self, from: Data(contentsOf: draft.appending(path: "status.json")))
            try JobApprovals(environment).allow(root, id, stored.request)
        }
        let final = jobs.appending(path: String(id), directoryHint: .isDirectory)
        try files.moveItem(at: draft, to: final)
        let folder = try JobFolder(final)
        folder.appendEvent(status)
        return folder
    }
}
