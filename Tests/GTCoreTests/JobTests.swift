import Foundation
import Testing
@testable import GTCore

@Suite(.timeLimit(.minutes(2))) struct JobTests {
    // MARK: Approval

    @Test func everyGPUJobWaitsForApproval() async throws {
        let bench = try await JobBench()
        for caller in [Caller.hand, .cli, .agent] {
            let asked = try await bench.center.enqueue(dummyRequest(caller: caller))
            #expect(asked.state == .waitingForApproval)
            try await Task.sleep(for: .milliseconds(300))
            #expect(try await bench.center.job(asked.id).state == .waitingForApproval)
            #expect(try bench.folder(asked.id).worker == nil)
            #expect(try await bench.center.approve(asked.id).state == .queued)
            #expect(try await bench.wait(asked.id).state == .done)
            await #expect(throws: CommandError.self) { try await bench.center.approve(asked.id) }
        }
        let byHand = try await bench.center.start(dummyRequest())
        let light = try await bench.center.enqueue(dummyRequest(lane: .cpu, caller: .agent))
        #expect(byHand.state == .queued && light.state == .queued)
        let done = try await bench.wait(byHand.id)
        #expect(done.state == .done && done.progress == 1 && done.metrics["result"]?["psnr"] == .number(30.5))
        #expect(try await bench.wait(light.id).state == .done)
    }

    /// A phone signs one request. A job that is another one by then must not start.
    @Test func approvesOnlyTheExpectedRequest() async throws {
        let bench = try await JobBench()
        let job = try await bench.center.enqueue(dummyRequest(["seconds": 0], caller: .agent))
        await #expect(throws: CommandError.self) { try await bench.center.approve(job.id, expecting: dummyRequest(["seconds": 1], caller: .agent)) }
        #expect(try await bench.center.job(job.id).state == .waitingForApproval)
        #expect(try await bench.center.approve(job.id, expecting: job.request).state == .queued)
        try await bench.wait(job.id)
    }

    @Test func allowanceLastsAsLongAsTheCenter() async throws {
        let bench = try await JobBench()
        await bench.center.allowGPURuns(upTo: 60)
        let short = try await bench.center.enqueue(dummyRequest(caller: .agent, timeLimit: 60))
        let long = try await bench.center.enqueue(dummyRequest(caller: .agent, timeLimit: 61))
        let later = try await bench.newCenter().enqueue(dummyRequest(caller: .agent, timeLimit: 60))
        #expect(short.state == .queued && long.state == .waitingForApproval && later.state == .waitingForApproval)
        try await bench.wait(short.id)
    }

    // MARK: Lanes

    @Test func oneGPUJobAtATimeAcrossProjects() async throws {
        let first = try await JobBench(), second = try await JobBench(sharing: first)
        let a = try await first.center.start(dummyRequest(["seconds": 1]))
        try await first.wait(a.id) { $0.state == .running }
        let b = try await second.center.start(dummyRequest())
        try await second.wait(b.id) { $0.message == "Waiting for the GPU" }
        #expect(try await first.center.job(a.id).state == .running)
        #expect(try await second.center.job(b.id).state == .queued)
        #expect(try await first.wait(a.id).state == .done)
        #expect(try await second.wait(b.id).state == .done)
        #expect(try first.span(a.id).upperBound <= second.span(b.id).lowerBound)
    }

    @Test func twoCPUJobsBesideTheGPU() async throws {
        let bench = try await JobBench()
        let gpu = try await bench.center.start(dummyRequest(["seconds": 20]))
        for _ in 0..<3 { _ = try await bench.center.start(dummyRequest(["seconds": 20], lane: .cpu)) }
        try await bench.wait(gpu.id) { $0.state == .running }
        var running: [JobStatus] = []
        for _ in 0..<200 where running.count < 2 {
            running = try await bench.center.jobs().filter { $0.request.lane == .cpu && $0.state == .running }
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(500))
        let all = try await bench.center.jobs()
        #expect(all.map(\.id) == [1, 2, 3, 4])
        #expect(all.filter { $0.request.lane == .cpu && $0.state == .running }.count == 2)
        #expect(all.filter { $0.state == .queued }.count == 1)
        for job in all { _ = try await bench.center.cancel(job.id) }
        for job in all { #expect(try await bench.wait(job.id).state == .canceled) }
    }

    // MARK: Crashes

    @Test func killedWorkerFailsAndTheNextStarts() async throws {
        let bench = try await JobBench()
        let a = try await bench.center.start(dummyRequest(["seconds": 30]))
        try await bench.wait(a.id) { $0.state == .running }
        let b = try await bench.center.start(dummyRequest())
        try await bench.wait(b.id) { $0.message == "Waiting for the GPU" }
        try bench.kill(a.id)
        let dead = try await bench.wait(a.id, seconds: 3)
        #expect(dead.state == .failed && dead.error?.code == "job.workerDied")
        #expect(dead.error?.log == ".gametools/jobs/1/log.txt")
        #expect(try bench.log(a.id).contains("begin"))
        #expect(try await bench.wait(b.id).state == .done)
    }

    @Test func killedWhileWaitingForTheGPU() async throws {
        let bench = try await JobBench()
        let a = try await bench.center.start(dummyRequest(["seconds": 30]))
        try await bench.wait(a.id) { $0.state == .running }
        let b = try await bench.center.start(dummyRequest())
        try await bench.wait(b.id) { $0.message == "Waiting for the GPU" }
        try bench.kill(b.id)
        #expect(try await bench.wait(b.id, seconds: 3).error?.code == "job.workerDied")
        _ = try await bench.center.cancel(a.id)
        try await bench.wait(a.id)
    }

    @Test func restartFindsTheRunningJob() async throws {
        let bench = try await JobBench()
        let job: Int
        do {
            let center = bench.newCenter()
            job = try await center.start(dummyRequest(["seconds": 1])).id
            try await bench.wait(job, center) { $0.state == .running }
        }
        let pid = try #require(try bench.folder(job).worker?.pid)
        #expect(getsid(pid) == pid)   // its own session, so it outlives the app
        let next = bench.newCenter()
        #expect(try await next.job(job).state == .running)
        #expect(try await bench.wait(job, next).state == .done)
    }

    @Test func approvedJobWithoutAWorkerIsStartedAfterACrash() async throws {
        let bench = try await JobBench()
        let job = try await bench.center.enqueue(dummyRequest(caller: .cli)).id
        // This worker ends before it begins, as if the app stopped between approving and starting.
        #expect(try await bench.newCenter(worker: URL(fileURLWithPath: "/usr/bin/false")).approve(job).state == .queued)
        #expect(try await bench.wait(job, bench.newCenter()).state == .done)
    }

    @Test func aFinishedResultSurvivesACrashBeforeTheLastWrite() async throws {
        let bench = try await JobBench()
        let job = try await bench.center.start(dummyRequest()).id
        var status = try await bench.wait(job)
        try await bench.wait(job) { _ in (try? FileLock.attempt(bench.folder(job).lock)) != nil }
        status.state = .running
        try bench.folder(job).write(status)
        #expect(try await bench.newCenter().job(job).state == .done)
    }

    @Test func aWorkerThatCannotStartFails() async throws {
        let missing = try await JobBench(program: URL(fileURLWithPath: "/nonexistent/gametools"))
        let a = try await missing.center.start(dummyRequest())
        #expect(a.state == .failed && a.error?.code == "job.cannotStart")
        let broken = try await JobBench(program: URL(fileURLWithPath: "/usr/bin/false"))
        let b = try await broken.center.start(dummyRequest())
        #expect(try await broken.wait(b.id, seconds: 5).error?.code == "job.cannotStart")
    }

    // MARK: Stopping

    @Test func cancelBeforeStart() async throws {
        let bench = try await JobBench()
        let waiting = try await bench.center.enqueue(dummyRequest(caller: .cli))
        #expect(try await bench.center.cancel(waiting.id).state == .canceled)
        await #expect(throws: CommandError.self) { try await bench.center.approve(waiting.id) }
        #expect(try bench.folder(waiting.id).worker == nil)
    }

    @Test func cancelWhileWaitingAndWhileRunning() async throws {
        let bench = try await JobBench()
        let a = try await bench.center.start(dummyRequest(["seconds": 30]))
        try await bench.wait(a.id) { $0.state == .running }
        let b = try await bench.center.start(dummyRequest())
        try await bench.wait(b.id) { $0.message == "Waiting for the GPU" }
        #expect(try await bench.center.cancel(b.id).state == .stopping)
        #expect(try await bench.wait(b.id, seconds: 2).state == .canceled)
        #expect(try !bench.log(b.id).contains("begin"))
        _ = try await bench.center.cancel(a.id)
        let stopped = try await bench.wait(a.id, seconds: 2)
        #expect(stopped.state == .canceled && stopped.error == nil)
        // The worker says that it stopped, and empties the folder right after.
        let output = try bench.folder(a.id).output.path, end = ContinuousClock.now + .seconds(2)
        while try !FileManager.default.contentsOfDirectory(atPath: output).isEmpty, .now < end { try await Task.sleep(for: .milliseconds(20)) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: output).isEmpty)
        #expect(try await bench.center.cancel(a.id).state == .canceled)
    }

    @Test func timeLimit() async throws {
        let bench = try await JobBench()
        let job = try await bench.center.start(dummyRequest(["seconds": 30], timeLimit: 0.5))
        let status = try await bench.wait(job.id, seconds: 8)
        #expect(status.state == .failed && status.error?.code == "job.timeLimit" && status.error?.log != nil)
        let span = try bench.span(job.id)
        #expect(span.upperBound - span.lowerBound >= 0.4 && span.upperBound - span.lowerBound < 2)
    }

    @Test func aRunnerThatNeverChecksIsEnded() async throws {
        let bench = try await JobBench(grace: 0.5)
        let job = try await bench.center.start(dummyRequest(["seconds": 30, "deaf": true], timeLimit: 0.5))
        #expect(try await bench.wait(job.id, seconds: 8).error?.code == "job.timeLimit")
        let next = try await bench.center.start(dummyRequest())
        #expect(try await bench.wait(next.id).state == .done)
    }

    // MARK: Checks and failures

    @Test func inputsAreCheckedBeforeTheRun() async throws {
        let bench = try await JobBench()
        let file = bench.root.appending(path: "Assets/clay.txt")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("clay".utf8).write(to: file)
        let hash = try FileHash.sha256(of: file)
        var manifest = Manifest(projectID: "p")
        manifest.assets["m1"] = AssetRecord(Asset(id: "m1", name: "Clay", kind: "material", tool: "material", path: "Assets/clay.txt", sha256: hash, origin: nil))
        try manifest.data().write(to: bench.root.appending(path: "project.json"))
        let source = [AssetSource(asset: "m1", sha256: hash, role: "material")]

        let good = try await bench.center.start(dummyRequest(sources: source))
        #expect(try await bench.wait(good.id).state == .done)
        #expect(try String(contentsOf: bench.folder(good.id).output.appending(path: "made.dummy"), encoding: .utf8) == "clay used")

        let late = try await bench.center.enqueue(dummyRequest(caller: .agent, sources: source))
        try Data("mud".utf8).write(to: file)
        _ = try await bench.center.approve(late.id)
        #expect(try await bench.wait(late.id).error?.code == "job.sourceChanged")
        #expect(try !bench.log(late.id).contains("begin"))

        let gone = try await bench.center.start(dummyRequest(sources: [AssetSource(asset: "x", sha256: hash, role: "material")]))
        #expect(try await bench.wait(gone.id).error?.code == "job.sourceMissing")
    }

    @Test func failuresSayWhy() async throws {
        let bench = try await JobBench()
        let cases: [(JobRequest, String)] = [
            (dummyRequest(["fail": true]), "dummy.failed"),
            (dummyRequest(["noFile": true]), "job.noResult"),
            (dummyRequest(disk: 1_000_000_000_000_000), "job.diskSpace"),
            (JobRequest(command: "other.run", input: [:], lane: .cpu, caller: .hand, sources: [], timeLimit: 1, diskEstimate: 0,
                        resultName: "X", resultKind: "x", tool: "x"), "job.noRunner"),
        ]
        for (request, code) in cases {
            let id = try await bench.center.start(request).id
            let status = try await bench.wait(id)
            #expect(status.state == .failed && status.error?.code == code && status.error?.log == status.log)
        }
        // Something is already in the output folder.
        let job = try await bench.center.enqueue(dummyRequest(caller: .cli)).id
        try Data("old".utf8).write(to: bench.folder(job).output.appending(path: "old"))
        _ = try await bench.center.approve(job)
        #expect(try await bench.wait(job).error?.code == "job.outputExists")

        await #expect(throws: CommandError.self) { try await bench.center.start(dummyRequest(timeLimit: 0)) }
        await #expect(throws: CommandError.self) { try await bench.center.start(dummyRequest(timeLimit: .infinity)) }
        await #expect(throws: CommandError.self) { try await bench.center.job(99) }
    }

    @Test func manyReportsAreCheapAndNaNIsSafe() async throws {
        let bench = try await JobBench()
        let job = try await bench.center.start(dummyRequest(["reports": 100_000]))
        let status = try await bench.wait(job.id)
        #expect(status.state == .done && status.metrics["loss"] == .string("nan") && status.metrics["step"] == .int(99_999))
        let events = try String(contentsOf: bench.folder(job.id).url.appending(path: "events.jsonl"), encoding: .utf8).split(separator: "\n")
        #expect(events.count < 30)
        let span = try bench.span(job.id)
        #expect(span.upperBound - span.lowerBound < 5)   // a debug build
    }

    // MARK: Numbers

    @Test func numbersNeverRepeat() async throws {
        let bench = try await JobBench()
        var pipes: [(Process, Pipe)] = []
        for _ in 0..<2 {
            let process = Process(), pipe = Pipe()
            process.executableURL = bench.program
            process.arguments = ["create", bench.root.path, "25"]
            process.environment = bench.environment
            process.standardOutput = pipe
            try process.run()
            pipes.append((process, pipe))
        }
        var ids: [Int] = []
        for (process, pipe) in pipes {
            ids += String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").compactMap { Int($0) }
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
        }
        #expect(ids.sorted() == Array(1...50))
        try FileManager.default.removeItem(at: bench.folder(50).url)
        #expect(try await bench.center.enqueue(dummyRequest(caller: .cli)).id == 51)
    }

    // MARK: Adding results

    @Test func settleAddsOnce() async throws {
        let bench = try await JobBench(), project = FakeProject(bench.root)
        let job = try await bench.center.start(dummyRequest(["text": "hello"])).id
        _ = try await bench.center.settle(into: project)   // most likely too early, which is fine
        try await bench.wait(job)
        async let one = bench.center.settle(into: project)
        async let two = bench.center.settle(into: project)
        async let three = bench.newCenter().settle(into: project)
        _ = try await (one, two, three)
        _ = try await bench.newCenter().settle(into: project)
        let assets = await project.assets()
        #expect(assets.count == 1)
        let asset = try #require(assets.first)
        #expect(asset.name == "Brick" && asset.origin == Origin(command: "dummy.run", settings: ["text": "hello"]))
        #expect(try String(contentsOf: project.url(of: asset), encoding: .utf8) == "hello")
        #expect(try await bench.center.job(job).asset == asset.id)
    }

    /// The first settle after "done" must find the result, although the worker may still be exiting.
    @Test func settleRightAfterDoneFindsTheResult() async throws {
        let bench = try await JobBench(), project = FakeProject(bench.root)
        for round in 1...25 {
            let job = try await bench.center.start(dummyRequest(["text": "hello"], name: "Brick \(round)a")).id
            try await bench.wait(job)
            #expect(try await bench.center.settle(into: project).count == 1, "round \(round)")
        }
        #expect(await project.assets().count == 25)
    }

    @Test func settleAfterACrashBetweenAddAndMark() async throws {
        let bench = try await JobBench(), project = FakeProject(bench.root)
        // Two equal jobs, so a match by content alone would mix them up.
        let first = try await bench.center.start(dummyRequest(["weight": 1.0])).id
        let second = try await bench.center.start(dummyRequest(["weight": 1.0])).id
        try await bench.wait(first); try await bench.wait(second)
        await project.cause(.afterAdd)
        await #expect(throws: CommandError.self) { try await bench.center.settle(into: project) }
        await project.cause(.none)
        _ = try await bench.newCenter().settle(into: project)
        let assets = await project.assets()
        #expect(assets.count == 2)
        let marked = try await [bench.center.job(first).asset, bench.center.job(second).asset]
        #expect(Set(marked) == Set(assets.map(\.id)))
        #expect(try await bench.newCenter().settle(into: project).isEmpty)
    }

    @Test func aNameOfAnotherKindIsFree() async throws {
        let bench = try await JobBench(), project = FakeProject(bench.root)
        await project.put("Brick", kind: "material")
        let job = try await bench.center.start(dummyRequest()).id
        try await bench.wait(job)
        // The result gets the name of what it was made from, as the help of the commands says.
        #expect(try await bench.center.settle(into: project).map(\.name) == ["Brick"])
    }

    @Test func takenNamesAndFailedAddsLoseNothing() async throws {
        let bench = try await JobBench(), project = FakeProject(bench.root)
        let source = AssetSource(asset: "m1", sha256: "original", role: "material")
        let old = bench.root.appending(path: "Assets/Brick 2.dummy")
        try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: old)   // on disk only, so add itself refuses it
        await project.put("brick")
        let job = try await bench.center.start(dummyRequest()).id
        var status = try await bench.wait(job)
        status = JobStatus(id: job, request: dummyRequest(sources: [source]), state: .done, progress: 1, log: status.log)
        try bench.folder(job).write(status)

        await project.cause(.beforeAdd)
        await #expect(throws: CommandError.self) { try await bench.center.settle(into: project) }
        let kept = try await bench.center.job(job)
        #expect(kept.state == .done && kept.asset == nil && kept.error?.code == "disk.full")
        await project.cause(.none)
        let added = try await bench.center.settle(into: project)
        #expect(added.map(\.name) == ["Brick 3"] && added.first?.origin?.sources == [source])
        let settled = try await bench.center.job(job)
        #expect(settled.message.contains("Brick 3") && settled.error == nil)
        #expect(try String(contentsOf: old, encoding: .utf8) == "old")
    }

    @Test func withARealProjectAChangedInputMakesTheResultOutOfDate() async throws {
        let bench = try await JobBench()
        let store = try await ProjectStore.create(at: bench.base.appending(path: "Real", directoryHint: .isDirectory))
        func stage(_ text: String) async throws -> URL {
            let url = try await store.stagingFolder().appending(path: "clay.txt")
            try Data(text.utf8).write(to: url)
            return url
        }
        let clay = try await store.add(staged: stage("clay"), name: "Clay", kind: "material", tool: "material", origin: nil, caller: .hand)
        let center = JobCenter(projectRoot: store.root, workerExecutable: bench.program, environment: bench.environment)
        let source = AssetSource(asset: clay.id, sha256: clay.sha256, role: "material")
        for _ in 0..<2 {
            let job = try await center.start(dummyRequest(sources: [source])).id
            #expect(try await bench.wait(job, center).state == .done)
        }
        _ = try await store.replace(clay.id, staged: stage("mud"), origin: nil, caller: .hand)
        let added = try await center.settle(into: store)
        #expect(added.map(\.name) == ["Brick", "Brick 2"])
        for asset in added { #expect(try await store.state(of: asset) == .outOfDate) }
        #expect(try await center.settle(into: store).isEmpty)
        await store.close()
    }
}
