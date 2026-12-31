import Foundation
import GTCore
import FaceAnimationStudioKit
@testable import FaceModule

let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../../Face Animation Studio/Examples").standardizedFileURL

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
    let registry = CommandRegistry(modules: [ProjectModule.self, FaceModule.self])

    init() async throws {
        let temporary = FileManager.default.temporaryDirectory
        setenv("GAMETOOLS_STATE_DIR", temporary.appending(path: "gt-face-state-\(getpid())").path, 1)
        folder = temporary.appending(path: "gt-face-\(UUID().uuidString)", directoryHint: .isDirectory)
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

}

func tree(_ folder: URL) throws -> [String] { try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted() }
