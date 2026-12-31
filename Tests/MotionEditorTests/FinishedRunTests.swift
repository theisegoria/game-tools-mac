import Foundation
import GTCore
import Testing
@testable import MotionEditor
@testable import MotionModule

/// Remembers what was asked and starts nothing.
private actor WaitingJobs: JobAccess {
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

@MainActor struct FinishedRunTests {
    /// The report of a finished run joins the project it was made from. That must not make the run out of date. A real change must.
    @Test func aRunStaysCurrentWithItsReport() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "gt-motion-run-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        setenv("GAMETOOLS_STATE_DIR", folder.appending(path: "state").path, 1)
        let store = try await ProjectStore.create(at: folder.appending(path: "Game", directoryHint: .isDirectory), kinds: MotionModule.assetKinds)
        let registry = CommandRegistry(modules: [MotionModule.self]), jobs = WaitingJobs()
        func run(_ name: String, _ input: JSONValue) async throws {
            let answer = await registry.run(name, input: input, context: CommandContext(caller: .cli, project: store, jobs: jobs, dryRun: false))
            if let error = answer.error { throw error }
        }
        try await run("motion.create", ["name": "Run"])
        try await run("motion.set", ["motion": "Run", "setting": "clip.1.trim", "value": "0-119"])

        // A real training of two seconds of motion, as the worker and the job center do it.
        try await run("motion.train", ["motion": "Run", "name": "Fit"])
        let request = try #require(await jobs.asked.first), motion = try await store.asset("Run"), file = store.url(of: motion)
        let output = try await store.stagingFolder()
        let result = try await MotionModule.jobRunners[0].run(JobRun(request: request, sources: ["motion": file], output: output,
                                                                     report: { _, _, _ in }, log: { _ in }, isStopping: { false }))
        let fit = try await store.add(staged: result.file, name: request.resultName, kind: request.resultKind, tool: request.tool,
                                      origin: Origin(command: request.command, settings: request.input, sources: request.sources), caller: .cli)
        #expect(try await store.state(of: fit) == .current)

        // The editor takes the report, and the app saves the project.
        let host = try MotionEditorHost(url: file, undoManager: UndoManager())
        try host.add(run: store.url(of: fit))
        #expect(host.isDirty)
        let staged = try await store.stagingFolder().appending(path: file.lastPathComponent)
        try host.takeSnapshot().encoded().write(to: staged)
        let saved = try await store.replace(motion.id, staged: staged, origin: motion.origin, caller: .hand)
        try host.markSaved(host.takeSnapshot())
        host.close()
        #expect(saved.sha256 != motion.sha256)
        #expect(try await store.state(of: fit) == .current, "the report made its own run out of date")

        for (setting, value) in [("speed", "0.8"), ("clip.1.trim", "0-100")] {
            try await run("motion.set", ["motion": "Run", "setting": .string(setting), "value": .string(value)])
            #expect(try await store.state(of: fit) == .outOfDate, "\(setting)")
            _ = try await store.undo()
        }
        #expect(try await store.state(of: fit) == .current, "every change is undone")
        await store.close()
    }
}
