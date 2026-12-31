import Foundation
import Synchronization

/// Runs commands for a process that does not keep the project open: the CLI and the MCP server.
/// It opens the project for one command and lets go. If the app has it open, the app runs the command.
/// Commands of this process that overlap use the same open project, with the app's rule: writes take turns, and reading and `job.` commands
/// never wait for them, so a question about a job is answered while a long export runs.
/// Another process still has to wait until this one lets go. Whoever waits gives up after `patience`.
public struct CommandHost: Sendable {
    let registry: CommandRegistry
    public let project: URL?
    let allowRead: [URL]?
    let workerExecutable: URL
    /// How long to wait for another process to let go of the project, and for other writes of this one.
    let patience: Duration
    private let shared: SharedProject?

    public init(registry: CommandRegistry, project: URL?, allowRead: [URL]? = nil, workerExecutable: URL, patience: Duration = .seconds(20)) {
        self.registry = registry; self.project = project; self.allowRead = allowRead
        self.workerExecutable = workerExecutable; self.patience = patience
        shared = project.map { SharedProject($0, kinds: registry.assetKinds, workerExecutable: workerExecutable) }
    }

    /// `ask` shows a question at a terminal and returns what the person typed. nil when nobody can answer there.
    /// It is used only when no other process has the project open: otherwise that window asks.
    public func execute(_ name: String, input: JSONValue, caller: Caller, dryRun: Bool = false,
                        ask: (@Sendable (String) -> String?)? = nil) async -> CommandAnswer {
        do {
            // Checked here too: the app knows neither this caller's reading rules nor its working folder.
            var checked = try registry.prepare(name, input: input, caller: caller, projectRoot: project, allowRead: allowRead)
            guard let project, let shared, let command = registry.command(name), command.needsProject else {
                return await registry.run(name, input: checked, context: CommandContext(caller: caller, project: nil, jobs: nil, dryRun: dryRun, allowRead: allowRead))
            }
            var deadline = ContinuousClock.now + patience
            let takesTurn = command.effect != .read && !dryRun && !name.hasPrefix("job.")
            let turn = takesTurn ? try await shared.takeTurn(until: deadline) : nil
            defer { if let turn { shared.endTurn(turn) } }
            var asks = TerminalApproval.isNeeded(command, caller: caller, dryRun: dryRun)
            while true {
                do {
                    let open = try await shared.enter()
                    if asks {
                        // The project is let go while the person reads.
                        let question: Result<TerminalApproval, any Error>
                        do { question = .success(try await TerminalApproval(command, checked, project: open.store, jobs: open.jobs)) } catch { question = .failure(error) }
                        await shared.leave()
                        let approval = try question.get()
                        try approval.check(name, ask)
                        checked = approval.input
                        asks = false
                        deadline = .now + patience
                        continue
                    }
                    let answer = await run(name, checked, open, caller: caller, dryRun: dryRun)
                    await shared.leave()
                    return answer
                } catch let locked as CommandError where locked.code == "project.locked" {
                    // An agent's call must be answered within 30 seconds.
                    let client = try OwnerClient(project: project)
                    let request = OwnerRequest(command: name, input: checked, caller: caller, dryRun: dryRun)
                    if let answer = try await client.send(request, timeout: caller == .agent ? .seconds(25) : nil) { return answer }
                    // Another command holds it for a moment.
                    guard .now < deadline else { throw locked }
                    try await Task.sleep(for: .milliseconds(Int.random(in: 20...80)))
                }
            }
        } catch {
            return CommandAnswer(command: name, failure: error)
        }
    }

    private func run(_ name: String, _ input: JSONValue, _ open: SharedProject.Open, caller: Caller, dryRun: Bool) async -> CommandAnswer {
        var notes: [String] = []
        if !dryRun {
            // In a task of its own: a client that cancels its question must not stop a result on its way into the project.
            let settling = Task { try await open.jobs.settle(into: open.store) }
            do { notes = try await settling.value.map { "A finished job added \($0.name)." } }
            catch { notes = ["Finished jobs could not be added: \(CommandError(wrapping: error).message)"] }
        }
        var answer = await registry.run(name, input: input, context: CommandContext(caller: caller, project: open.store, jobs: open.jobs, dryRun: dryRun, allowRead: allowRead))
        answer.warnings += notes + (await open.store.takeNotices())
        return answer
    }
}

/// The project, open for as long as at least one command uses it.
private actor SharedProject {
    /// Writes in the order they came. The first one is at work.
    private let turns = Mutex<(next: Int, waiting: [Int])>((0, []))

    nonisolated func takeTurn(until deadline: ContinuousClock.Instant) async throws -> Int {
        let mine = turns.withLock { t in t.next += 1; t.waiting.append(t.next); return t.next }
        do {
            while turns.withLock({ $0.waiting.first != mine }) {
                guard .now < deadline else {
                    throw CommandError("project.busy", "Other commands are still changing this project. Nothing was done.", next: "Wait for them, then try again.")
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            return mine
        } catch {
            endTurn(mine)
            throw error
        }
    }
    nonisolated func endTurn(_ turn: Int) { turns.withLock { $0.waiting.removeAll { $0 == turn } } }

    struct Open: Sendable { let store: ProjectStore, jobs: JobCenter }

    private let url: URL, kinds: [AssetKind], workerExecutable: URL
    private var opening: Task<Open, any Error>?
    private var closing: Task<Void, Never>?
    private var round = 0, users = 0
    /// Kept while the process runs, because it takes leave of workers that ended.
    private var jobs: JobCenter?

    init(_ url: URL, kinds: [AssetKind], workerExecutable: URL) { self.url = url; self.kinds = kinds; self.workerExecutable = workerExecutable }

    /// Call `leave` once for every `enter` that did not throw.
    func enter() async throws -> Open {
        while let last = closing {
            await last.value
            if closing == last { closing = nil }
        }
        if opening == nil { round += 1; users = 0 }
        let mine = round, task = opening ?? Task { try await open() }
        opening = task
        users += 1
        do { return try await task.value } catch {
            if round == mine { opening = nil }
            throw error
        }
    }

    func leave() async {
        users -= 1
        guard users == 0, let task = opening else { return }
        opening = nil
        let last = Task { if let open = try? await task.value { await open.store.close() } }
        closing = last
        await last.value
    }

    private func open() async throws -> Open {
        let store = try await ProjectStore.open(at: url, kinds: kinds)
        let center = jobs ?? JobCenter(projectRoot: store.root, workerExecutable: workerExecutable)
        jobs = center
        return Open(store: store, jobs: center)
    }
}
