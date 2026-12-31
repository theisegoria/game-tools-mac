import Foundation

/// One input or output field. The CLI option, the MCP property and the document row all come from it.
public struct Field: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case string, int, number, bool
        /// An existing file or folder outside the project. The caller must be allowed to read it.
        case inputPath
        /// A new file inside the project. Never replaces an existing one.
        case outputPath
        /// The id or name of an asset in the open project.
        case asset
        case choice([String])
        case list
        case object
    }
    public let name: String
    public let kind: Kind
    public let summary: String
    public let required: Bool
    /// Position on the command line. nil means `--name value`.
    public let position: Int?
    public let defaultValue: JSONValue?
    public let range: ClosedRange<Double>?

    public init(_ name: String, _ kind: Kind, _ summary: String, required: Bool = false, position: Int? = nil,
                default defaultValue: JSONValue? = nil, range: ClosedRange<Double>? = nil) {
        self.name = name; self.kind = kind; self.summary = summary; self.required = required
        self.position = position; self.defaultValue = defaultValue; self.range = range
    }
}

public struct Schema: Sendable, Hashable {
    public let fields: [Field]
    public init(_ fields: [Field] = []) { self.fields = fields }
}

public enum Lane: String, Sendable, Hashable, Codable { case cpu, gpu }

public enum Effect: Sendable, Hashable {
    case read
    case write
    /// Returns a job number at once. The work happens in `gametools worker`.
    case job(Lane)
    /// Makes sound or drives hardware.
    case device
    case network
}

/// Who asked. `hand` is only ever set by the app for a real user action.
public enum Caller: String, Sendable, Hashable, Codable { case hand, cli, agent }

public enum Approval: Sendable, Hashable {
    case never
    /// Asks when the caller is the CLI or an agent.
    case unlessByHand
    case always
}

public struct Command: Sendable {
    public let name: String            // tool.verb, stable once released
    public let summary: String
    public let input: Schema
    public let output: Schema
    public let effect: Effect
    public let approval: Approval
    /// Left out of MCP because only a person may do it, such as approving a job.
    public let personOnly: Bool
    public let needsProject: Bool
    /// Input is already validated against `input`, with defaults filled in.
    public let run: @Sendable (JSONValue, CommandContext) async throws -> CommandOutput

    public init(name: String, summary: String, input: Schema = Schema(), output: Schema = Schema(), effect: Effect,
                approval: Approval = .never, personOnly: Bool = false, needsProject: Bool = true,
                run: @escaping @Sendable (JSONValue, CommandContext) async throws -> CommandOutput) {
        self.name = name; self.summary = summary; self.input = input; self.output = output; self.effect = effect
        self.approval = approval; self.personOnly = personOnly; self.needsProject = needsProject; self.run = run
    }
}

public struct OutputFile: Sendable, Hashable, Codable {
    public let path: String
    public let size: Int
    public let sha256: String
    public init(path: String, size: Int, sha256: String) { self.path = path; self.size = size; self.sha256 = sha256 }
}

public struct CommandOutput: Sendable, Hashable, Codable {
    public var result: JSONValue
    public var outputs: [OutputFile]
    public var job: Int?
    public var warnings: [String]
    /// For a check that ran and found faults. The answer is an error then, so scripts notice, and keeps the result that says what was found.
    public var failed: CommandError?
    public init(_ result: JSONValue = .object([:]), outputs: [OutputFile] = [], job: Int? = nil, warnings: [String] = [], failed: CommandError? = nil) {
        self.result = result; self.outputs = outputs; self.job = job; self.warnings = warnings; self.failed = failed
    }
}

public struct CommandError: Error, Sendable, Hashable, Codable, LocalizedError {
    public let code: String            // stable, such as "asset.notFound"
    public let message: String
    public let next: String?
    public let log: String?
    public init(_ code: String, _ message: String, next: String? = nil, log: String? = nil) {
        self.code = code; self.message = message; self.next = next; self.log = log
    }
    /// Codes that start with "usage." exit with 64. Everything else exits with 1.
    public var exitCode: Int32 { code.hasPrefix("usage.") ? 64 : 1 }
    public var errorDescription: String? { message }
}

public struct CommandContext: Sendable {
    public let caller: Caller
    public let project: (any ProjectAccess)?
    public let jobs: (any JobAccess)?
    /// Check everything and report what would happen. Write nothing.
    public let dryRun: Bool
    /// Folders outside the project that this caller may read. nil means anywhere (the app and the CLI).
    public let allowRead: [URL]?
    public init(caller: Caller, project: (any ProjectAccess)?, jobs: (any JobAccess)?, dryRun: Bool = false, allowRead: [URL]? = nil) {
        self.caller = caller; self.project = project; self.jobs = jobs; self.dryRun = dryRun; self.allowRead = allowRead
    }
    public func requireProject() throws -> any ProjectAccess {
        guard let project else { throw CommandError("usage.noProject", "This command needs a project.", next: "Pass --project <folder>.") }
        return project
    }
    public func requireJobs() throws -> any JobAccess {
        guard let jobs else { throw CommandError("job.unavailable", "Jobs are not available here.") }
        return jobs
    }
}
