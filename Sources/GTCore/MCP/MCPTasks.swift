import Foundation

/// A started job, as MCP's Tasks extension shows it. It is stored in the job's folder, so it outlives this server and goes when the job goes.
/// Specification: https://github.com/modelcontextprotocol/ext-tasks/blob/main/specification/2026-07-28/tasks.md
struct MCPTask: Codable, Sendable {
    static let file = "mcp-task.json"
    /// The job's number and a random part. Only the client that started the job is told the whole id.
    let id: String
    let job: Int
    let command: String
    let created: Date

    static func folder(_ job: Int, _ project: URL) throws -> JobFolder {
        try JobFolder(JobFolder.jobsRoot(project).appending(path: String(job), directoryHint: .isDirectory))
    }

    /// Saved to disk before the client hears of it, so its first question always finds it.
    init(job: Int, command: String, project: URL) throws {
        id = "\(job)-\(UUID().uuidString.lowercased())"
        self.job = job; self.command = command; created = .now
        try Self.folder(job, project).write(self, to: Self.file)
    }

    static func find(_ id: String, project: URL) -> MCPTask? {
        guard id.utf8.count <= 64, let job = id.split(separator: "-").first.flatMap({ Int($0) }),
              let task: MCPTask = try? folder(job, project).read(file), task.id == id else { return nil }
        return task
    }

    /// When the job last changed.
    func updated(_ project: URL) -> Date {
        let url = try? Self.folder(job, project).url.appending(path: "status.json")
        let date = url.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
        return max(created, date ?? created)
    }
}

/// Tasks are an extra way to follow a job. The plain job tools do the same for every client.
/// A task cannot approve its job. A waiting job is "working" and asks the client for nothing, because the client is the agent and not the person.
extension MCPServer {
    static let tasksExtension = "io.modelcontextprotocol/tasks"
    static let pollEvery = 2000

    /// A task needs a project that holds the job, and the commands that look after jobs.
    var hasTasks: Bool { project != nil && ["job.status", "job.result", "job.cancel"].allSatisfy { registry.command($0).map(isOffered) ?? false } }

    static func needsTasks(_ id: RequestID) -> MCPMessage {
        error(id, -32021, "Missing required client capability", data: ["requiredCapabilities": ["extensions": [tasksExtension: [:]]]])
    }

    /// The new task when a tool call started a job. nil for every other result, which the client then gets as it is.
    func startedTask(_ result: JSONValue) async -> JSONValue? {
        guard hasTasks, let project, let started = result["structuredContent"], started["ok"] == true, let job = started["job"]?.intValue,
              let command = started["command"]?.stringValue.flatMap(registry.command), case .job = command.effect,
              let task = try? MCPTask(job: job, command: command.name, project: project) else { return nil }
        var status = "working", message = "Job \(job) has started."
        if let state = try? await state(of: task) { status = state.status; message = state.message }
        // The task takes the place of the first answer, so its warnings go here.
        let warnings = started["warnings"]?.arrayValue?.compactMap(\.stringValue) ?? []
        return .object(fields(task, status, ([message] + warnings).joined(separator: " "), project))
    }

    func readTask(_ id: RequestID, _ method: String, _ params: JSONValue?) -> Reply {
        guard let project, let name = params?["taskId"]?.stringValue else { return .now(Self.error(id, -32602, "taskId must be a string")) }
        if method == "tasks/update" {
            guard case .object? = params?["inputResponses"] else { return .now(Self.error(id, -32602, "inputResponses must be an object")) }
        }
        return .work(Work(id: id, canBeDropped: true, canStop: method == "tasks/get", refuse: { trouble in
            Self.error(id, -32603, trouble == .busy ? "\(Self.maxRunning) commands are still running. Try again later" : "The task did not answer in time. Try again")
        }, run: {
            guard let task = MCPTask.find(name, project: project) else { return Self.error(id, -32602, "Task not found") }
            do {
                switch method {
                case "tasks/get":
                    let state = try await state(of: task)
                    var fields = fields(task, state.status, state.message, project)
                    fields["result"] = state.result
                    return Self.answer(id, complete(.object(fields)))
                case "tasks/cancel": _ = try await ask("job.cancel", task)
                default: break      // tasks/update: this server never asks for input, so there is nothing its answers could belong to
                }
                return Self.answer(id, complete([:]))
            } catch {
                let cause = CommandError(wrapping: error)
                if cause.code == "job.notFound" { return Self.error(id, -32602, "Task not found") }
                return Self.error(id, -32603, cause.message, data: ["code": .string(cause.code)])
            }
        }))
    }

    private func fields(_ task: MCPTask, _ status: String, _ message: String, _ project: URL) -> [String: JSONValue] {
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return ["taskId": .string(task.id), "status": .string(status), "statusMessage": .string(message),
                "createdAt": .string(task.created.formatted(style)), "lastUpdatedAt": .string(task.updated(project).formatted(style)),
                "ttlMs": .null, "pollIntervalMs": .int(Self.pollEvery)]     // no time limit: a job stays with its project
    }

    /// Runs one of the plain job commands for a task.
    private func ask(_ name: String, _ task: MCPTask) async throws -> CommandAnswer {
        guard let command = registry.command(name) else { throw CommandError("usage.unknownCommand", "There is no command \"\(name)\".") }
        let answer = await answer(command, ["job": .int(task.job)])
        if let error = answer.error { throw error }
        return answer
    }

    /// `result` is there once the task is completed: what the tool call would have returned if it had waited.
    /// A job that failed is a completed task with an error in its result. "failed" is only for errors of the protocol itself.
    private func state(of task: MCPTask) async throws -> (status: String, message: String, result: JSONValue?) {
        let job = try await ask("job.status", task).result, name = "Job \(task.job)"
        let detail = job["message"]?.stringValue ?? ""
        switch job["state"]?.stringValue.flatMap(JobState.init(rawValue:)) {
        case .canceled: return ("cancelled", "\(name) was canceled.", nil)
        case .failed: return ("completed", "\(name) failed: \(detail)", await finalResult(task))
        case .done:
            if job["asset"]?.stringValue != nil { return ("completed", "\(name) is finished.", await finalResult(task)) }
            // Finished, but not in the project. The next look tries again to add it.
            guard let error = job["error"], error != .null else { return ("working", "\(name) is finished. Its result is being added to the project.", nil) }
            let cause = CommandError(error["code"]?.stringValue ?? "job.notAdded", error["message"]?.stringValue ?? detail,
                                     next: error["next"]?.stringValue, log: error["log"]?.stringValue)
            return ("completed", cause.message, complete(Self.result(CommandAnswer(command: task.command, error: cause))))
        case .waitingForApproval: return ("working", "\(name) is waiting for a person's approval in the Game Tools app.", nil)
        case .running: return ("working", "\(name) is running, \(Int(min(max(job["progress"]?.doubleValue ?? 0, 0), 1) * 100))%: \(detail)", nil)
        default: return ("working", "\(name): \(detail)", nil)
        }
    }

    private func finalResult(_ task: MCPTask) async -> JSONValue {
        var answer: CommandAnswer
        do { answer = try await ask("job.result", task) } catch { answer = CommandAnswer(command: task.command, failure: error) }
        answer.command = task.command
        return complete(Self.result(answer))
    }
}
