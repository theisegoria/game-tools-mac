import Foundation
import Testing
@testable import GTCore

/// No job starts that nobody allowed, none is stopped by a stranger, and no finished work is thrown away.
@Suite(.timeLimit(.minutes(2))) struct JobSafetyTests {
    private let nothing = URL(fileURLWithPath: "/usr/bin/false")   // a worker that ends before it begins
    private func code(_ body: () async throws -> Void) async -> String? {
        do { try await body(); return nil } catch { return (error as? CommandError)?.code ?? "\(error)" }
    }
    private func files(_ folder: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }

    // MARK: Starting

    /// A project from another Mac, a copy or a download may hold a job that says it is queued.
    @Test(arguments: [Lane.gpu, .cpu]) func aCopiedProjectAsksAgain(_ lane: Lane) async throws {
        let bench = try await JobBench()
        let job = try await bench.newCenter(worker: nothing).start(dummyRequest(lane: lane)).id
        #expect(try bench.folder(job).readStatus().state == .queued)
        let copy = bench.base.appending(path: "Copy", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: bench.root, to: copy)

        let other = bench.newCenter(copy)
        #expect(try await other.job(job).state == .waitingForApproval)
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await other.jobs().map(\.state) == [.waitingForApproval])
        #expect(try JobFolder(JobFolder.jobsRoot(copy).appending(path: "\(job)")).worker == nil)
        // The one that was allowed goes on, and the copy runs after a yes.
        #expect(try await bench.wait(job).state == .done)
        _ = try await other.approve(job)
        #expect(try await bench.wait(job, other).state == .done)
    }

    /// The worker of the first project waits for its turn when the copy is made. The copy has no worker, but nothing in it was begun either.
    @Test(arguments: ["copied", "copied twice", "from an older version"]) func aCopyOfAWaitingJobAsksAgain(_ how: String) async throws {
        let bench = try await JobBench()
        let busy = try await bench.center.start(dummyRequest(["seconds": 30])).id
        try await bench.wait(busy) { $0.state == .running }
        let job = try await bench.center.start(dummyRequest()).id
        try await bench.wait(job) { $0.message == "Waiting for the GPU" }
        var copy = bench.base.appending(path: "Copy", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: bench.root, to: copy)
        if how == "copied twice" {
            let next = bench.base.appending(path: "Copy of the copy", directoryHint: .isDirectory)
            try FileManager.default.copyItem(at: copy, to: next)
            copy = next
        }
        let other = bench.newCenter(copy), folder = try JobFolder(JobFolder.jobsRoot(copy).appending(path: "\(job)"))
        if how == "from an older version" {
            // Its record doesn't say which lock it held, so nothing can be told apart.
            try folder.write(["pid": JSONValue.int(1), "started": .number(0)], to: "worker.json")
            #expect(try await other.job(job).error?.code == "job.workerDied")
        } else {
            #expect(try await other.job(job).state == .waitingForApproval)
            try await Task.sleep(for: .milliseconds(200))
            #expect(try await other.job(job).state == .waitingForApproval && folder.worker == nil)
        }
        // The one that ran when the copy was made had begun, so there it did stop.
        #expect(try await other.job(busy).error?.code == "job.workerDied")
        // The first project notices nothing.
        #expect(try await bench.center.job(job).message == "Waiting for the GPU" && bench.folder(job).worker != nil)
        _ = try await bench.center.cancel(busy)
        #expect(try await bench.wait(job).state == .done)
        guard how != "from an older version" else { return }
        _ = try await other.approve(job)
        #expect(try await bench.wait(job, other).state == .done)
    }

    /// Telling copies apart must not hide a worker that really died, also when the project was moved since.
    @Test(arguments: [false, true]) func aWaitingWorkerThatDiedIsNoCopy(_ moved: Bool) async throws {
        let bench = try await JobBench()
        let busy = try await bench.center.start(dummyRequest(["seconds": 30])).id
        try await bench.wait(busy) { $0.state == .running }
        let job = try await bench.center.start(dummyRequest()).id
        try await bench.wait(job) { $0.message == "Waiting for the GPU" }
        try bench.kill(job)
        let place = moved ? bench.base.appending(path: "Moved", directoryHint: .isDirectory) : bench.root
        if moved { try FileManager.default.moveItem(at: bench.root, to: place) }
        let center = bench.newCenter(place)
        #expect(try await bench.wait(job, center, seconds: 5).error?.code == "job.workerDied")
        _ = try await center.cancel(busy)
        try await bench.wait(busy, center)
    }

    /// Also what a project from before these records looks like: it asks, and does not fail.
    @Test func aQueuedJobNobodyAllowedAsks() async throws {
        let bench = try await JobBench()
        let job = try await bench.center.enqueue(dummyRequest(caller: .agent)).id
        var status = try bench.folder(job).readStatus()
        status.state = .queued
        try bench.folder(job).write(status)
        #expect(try await bench.newCenter().job(job).state == .waitingForApproval)
        _ = try await bench.center.approve(job)
        #expect(try await bench.wait(job).state == .done)
    }

    /// The yes was for one request. Another one under the same number asks again, and so does the same one a second time.
    @Test func approvalIsForOneRequestAndOneRun() async throws {
        let bench = try await JobBench()
        let job = try await bench.newCenter(worker: nothing).start(dummyRequest(["text": "small"])).id
        let allowed = try bench.folder(job).readStatus()
        let edited = JobStatus(id: job, request: dummyRequest(["text": "huge"], timeLimit: 900_000), state: .queued, log: allowed.log)
        try bench.folder(job).write(edited)
        try await bench.wait(job) { $0.state == .waitingForApproval }   // not at once: the first worker may still be ending
        try bench.folder(job).write(allowed)
        #expect(try await bench.wait(job).state == .done)
        try await bench.wait(job) { _ in (try? FileLock.attempt(bench.folder(job).lock)) != nil }

        // As if the folder was put back from a backup.
        for name in ["worker.json", "result.json", "launch.json"] { try FileManager.default.removeItem(at: bench.folder(job).url.appending(path: name)) }
        try FileManager.default.removeItem(at: bench.folder(job).output.appending(path: "made.dummy"))
        try FileManager.default.removeItem(at: bench.folder(job).output.appending(path: "partial"))
        try bench.folder(job).write(allowed)
        #expect(try await bench.newCenter().job(job).state == .waitingForApproval)
    }

    /// `gametools worker <folder>` started by hand.
    @Test func theWorkerChecksForItself() async throws {
        let bench = try await JobBench()
        let job = try await bench.center.enqueue(dummyRequest(caller: .agent)).id
        var status = try bench.folder(job).readStatus()
        status.state = .queued
        try bench.folder(job).write(status)
        let path = try bench.folder(job).url.path
        let end = try await offThread {
            let process = Process()
            process.executableURL = bench.program
            process.arguments = ["worker", path]
            process.environment = bench.environment
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }
        #expect(end == 1)
        #expect(try bench.log(job).isEmpty && bench.folder(job).worker == nil && files(bench.folder(job).output).isEmpty)
    }

    // MARK: Stopping

    /// Only a command that lets the caller choose the time can be asked with more of it.
    @Test(arguments: [true, false]) func aTimeLimitSaysWhatHelps(_ canChoose: Bool) async throws {
        let bench = try await JobBench()
        let job = try await bench.center.start(dummyRequest(canChoose ? ["seconds": 30, "minutes": 1] : ["seconds": 30], timeLimit: 0.5)).id
        let status = try await bench.wait(job)
        #expect(status.state == .failed && status.error?.code == "job.timeLimit" && status.error?.next?.contains(canChoose ? "more minutes" : "fewer steps") == true, "\(status)")
    }

    @Test func onlyItsCallerOrAPersonStopsAJob() async throws {
        let bench = try await JobBench(), project = FakeProject(bench.root)
        func cancel(_ id: Int, _ caller: Caller, dryRun: Bool = false) async -> CommandAnswer {
            await commandFakes.run("job.cancel", input: ["job": .int(id)], context: CommandContext(caller: caller, project: project, jobs: bench.center, dryRun: dryRun))
        }
        let long: JSONValue = ["seconds": 30]
        let mine = try await bench.center.start(dummyRequest(long)).id
        let tool = try await bench.center.enqueue(dummyRequest(long, lane: .cpu, caller: .cli)).id
        try await bench.wait(mine) { $0.state == .running }
        try await bench.wait(tool) { $0.state == .running }
        for (job, caller) in [(mine, Caller.agent), (mine, .cli), (tool, .agent)] {
            #expect(await cancel(job, caller).error?.code == "approval.required")
            let dry = await cancel(job, caller, dryRun: true)
            #expect(dry.ok && dry.warnings.count == 1)
            #expect(try await bench.center.job(job).state == .running)
        }
        #expect(await cancel(tool, .cli).ok)
        #expect(try await bench.wait(tool).state == .canceled)

        // Anyone may take back a job that only waits for a yes.
        for (owner, caller) in [(Caller.cli, Caller.agent), (.agent, .cli), (.agent, .agent)] {
            let waiting = try await bench.center.enqueue(dummyRequest(caller: owner)).id
            #expect(await cancel(waiting, caller).result["state"] == "canceled")
            #expect(await cancel(waiting, caller).ok)   // already stopped, which is fine
        }
        #expect(await cancel(mine, .hand).ok)
        #expect(try await bench.wait(mine).state == .canceled)

        let approved = try await bench.center.enqueue(dummyRequest(long, caller: .agent)).id
        _ = try await bench.center.approve(approved)
        try await bench.wait(approved) { $0.state == .running }
        #expect(await cancel(approved, .agent).ok)
        #expect(try await bench.wait(approved).state == .canceled)
    }

    /// A runner keeps what it needs to go on beside the output folder. Stopping leaves that alone, however the job stops.
    @Test func whatIsBesideTheOutputStays() async throws {
        let bench = try await JobBench()
        for stop in ["cancel", "limit", "kill"] {
            let job = try await bench.center.start(dummyRequest(["seconds": 30], timeLimit: stop == "limit" ? 0.5 : 30)).id
            try await bench.wait(job) { $0.state == .running }
            let saved = try bench.folder(job).url.appending(path: "checkpoint.ncheck")
            try Data("step 500".utf8).write(to: saved)
            if stop == "cancel" { _ = try await bench.center.cancel(job) }
            if stop == "kill" { try bench.kill(job) }
            #expect(try await bench.wait(job).state == (stop == "cancel" ? .canceled : .failed))
            #expect(try String(contentsOf: saved, encoding: .utf8) == "step 500", "\(stop)")
        }
    }

    // MARK: Finished work

    /// Something is in the way of result.json. It is tried again, and the files stay when that is no use.
    @Test func aResultThatCannotBeRecordedIsKept() async throws {
        let bench = try await JobBench(grace: 1)
        let job = try await bench.center.enqueue(dummyRequest(["text": "hours of work"], caller: .cli)).id
        let made = try bench.folder(job).output.appending(path: "made.dummy")
        try FileManager.default.createDirectory(at: bench.folder(job).url.appending(path: "result.json"), withIntermediateDirectories: false)
        _ = try await bench.center.approve(job)
        let status = try await bench.wait(job)
        #expect(status.state == .failed && status.error?.code == "job.notRecorded" && status.error?.next?.contains(".gametools/jobs/1/output") == true)
        #expect((try? String(contentsOf: made, encoding: .utf8)) == "hours of work")
    }

    @Test func aResultIsRecordedOnceItCanBe() async throws {
        let bench = try await JobBench(), project = FakeProject(bench.root)
        let job = try await bench.center.enqueue(dummyRequest(["text": "hours of work"], caller: .cli)).id
        let block = try bench.folder(job).url.appending(path: "result.json")
        try FileManager.default.createDirectory(at: block, withIntermediateDirectories: false)
        _ = try await bench.center.approve(job)
        try await bench.wait(job) { $0.state.isFinished || $0.message.hasPrefix("Finished") }
        try FileManager.default.removeItem(at: block)
        #expect(try await bench.wait(job).state == .done)
        let added = try await bench.center.settle(into: project)
        #expect(try added.map { try String(contentsOf: project.url(of: $0), encoding: .utf8) } == ["hours of work"])
    }

    @Test func aKilledWorkerLeavesItsFiles() async throws {
        let bench = try await JobBench()
        let job = try await bench.center.start(dummyRequest(["seconds": 30])).id
        try await bench.wait(job) { $0.message == "working" }
        try bench.kill(job)
        let dead = try await bench.wait(job)
        #expect(dead.error?.code == "job.workerDied")
        #expect(try files(bench.folder(job).output) == ["partial"])
    }

    /// A cancel that comes too late: the run has made its result anyway.
    @Test func aRunThatFinishedDespiteACancelKeepsItsFiles() async throws {
        let bench = try await JobBench()
        let job = try await bench.center.start(dummyRequest(["seconds": 6, "deaf": true])).id   // long enough to be seen on a busy Mac
        try await bench.wait(job) { $0.message == "working" }
        _ = try await bench.center.cancel(job)
        #expect(try await bench.wait(job).state == .canceled)
        #expect(try files(bench.folder(job).output) == ["made.dummy", "partial"])
    }

    /// The project folder gets another name while a job runs.
    @Test func aMovedProjectKeepsItsResult() async throws {
        let bench = try await JobBench(), place = bench.base.appending(path: "Renamed", directoryHint: .isDirectory)
        let job = try await bench.center.start(dummyRequest(["text": "hours of work", "moveTo": .string(place.path)])).id
        let end = ContinuousClock.now + .seconds(10)
        while !FileManager.default.fileExists(atPath: place.path), .now < end { try await Task.sleep(for: .milliseconds(20)) }
        let center = bench.newCenter(place), project = FakeProject(place)
        #expect(try await bench.wait(job, center).state == .done)
        let added = try await center.settle(into: project)
        #expect(try added.map { try String(contentsOf: project.url(of: $0), encoding: .utf8) } == ["hours of work"])
        #expect(!FileManager.default.fileExists(atPath: bench.root.path))
    }

    /// The runner doesn't listen and nothing can be written. The worker must still end, or it would hold the GPU.
    @Test func aWorkerThatCannotWriteStillEnds() async throws {
        let bench = try await JobBench(grace: 0.5)
        let job = try await bench.center.start(dummyRequest(["seconds": 60, "deaf": true], timeLimit: 5)).id   // long enough to be seen running on a busy Mac
        try await bench.wait(job) { $0.state == .running }
        let folder = try bench.folder(job)
        func allow(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.url.path) }
        try allow(0o555)
        defer { try? allow(0o755) }
        let end = ContinuousClock.now + .seconds(30)   // well before the 60 seconds
        var free = false
        while !free, .now < end {
            try await Task.sleep(for: .milliseconds(100))
            free = try FileLock.attempt(folder.lock) != nil
        }
        #expect(free)
        try allow(0o755)
        #expect(try await bench.wait(job).state == .failed)
    }

    // MARK: Names, links and the event list

    @Test(arguments: ["Brick ", " Brick", "a\\b", "a/b", "a\nb", ".a", String(repeating: "n", count: 240)])
    func aNameTheProjectRefusesIsRefusedAtOnce(_ name: String) async throws {
        let bench = try await JobBench()
        #expect(await code { _ = try await bench.center.enqueue(dummyRequest(caller: .cli, name: name)) } == "usage.badName")
        #expect(try await bench.center.jobs().isEmpty)
    }

    @Test func linksInAJobAreNotFollowed() async throws {
        let bench = try await JobBench(), files = FileManager.default
        let outside = bench.base.appending(path: "Private", directoryHint: .isDirectory), letter = outside.appending(path: "letter.txt")
        try files.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("dear".utf8).write(to: letter)
        // The run fails, because its output folder isn't empty. What is in there is not ours to clear.
        let job = try await bench.center.enqueue(dummyRequest(caller: .cli)).id
        try files.removeItem(at: bench.folder(job).output)
        try files.createSymbolicLink(at: bench.folder(job).output, withDestinationURL: outside)
        _ = try await bench.center.approve(job)
        #expect(try await bench.wait(job).state == .failed)
        #expect((try? String(contentsOf: letter, encoding: .utf8)) == "dear")
        // A whole job somewhere else.
        let next = try await bench.center.enqueue(dummyRequest(caller: .cli)).id
        try files.moveItem(at: bench.folder(next).url, to: outside.appending(path: "\(next)"))
        try files.createSymbolicLink(at: bench.folder(next).url, withDestinationURL: outside.appending(path: "\(next)"))
        #expect(await code { _ = try await bench.center.job(next) } == "job.notFound")
        #expect(try await bench.center.jobs().map(\.id) == [job])
    }

    /// result.json comes from the project folder, so it may name any file.
    @Test func aResultOutsideItsJobIsNotAdded() async throws {
        let bench = try await JobBench(), project = FakeProject(bench.root)
        let job = try await bench.center.start(dummyRequest()).id
        try await bench.wait(job)
        try await bench.wait(job) { _ in (try? FileLock.attempt(bench.folder(job).lock)) != nil }
        try Data("dear".utf8).write(to: bench.base.appending(path: "letter.dummy"))
        for file in ["../../../../../letter.dummy", "../status.json"] {
            try bench.folder(job).write(JobFolder.ResultRecord(file: file, result: .null), to: "result.json")
            #expect(await code { _ = try await bench.center.settle(into: project) } == "job.badResult")
        }
        #expect(await project.assets().isEmpty)
    }

    @Test func eventsHaveTheirDate() async throws {
        let bench = try await JobBench(), start = Date.now.addingTimeInterval(-1)
        let job = try await bench.center.start(dummyRequest()).id
        try await bench.wait(job)
        let lines = try String(contentsOf: bench.folder(job).url.appending(path: "events.jsonl"), encoding: .utf8).split(separator: "\n")
        #expect(lines.count >= 2)
        for line in lines {
            let time = try #require(try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))["time"]?.stringValue)
            let date = try? Date(time, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
            #expect(date.map { $0 >= start && $0 <= .now.addingTimeInterval(1) } == true, "\(time)")
        }
    }
}
