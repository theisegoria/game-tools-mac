import Foundation

public enum JobState: String, Sendable, Codable {
    case waitingForApproval, queued, running, paused, stopping, done, failed, canceled
    public var isFinished: Bool { self == .done || self == .failed || self == .canceled }
}

public struct JobRequest: Sendable, Hashable, Codable {
    public let command: String
    public let input: JSONValue
    public let lane: Lane
    public let caller: Caller
    /// The assets it reads, with the hashes they had when it was asked for.
    public let sources: [AssetSource]
    public let timeLimit: Double       // seconds; the worker stops the run after this
    public let diskEstimate: Int       // bytes
    public let resultName: String      // the name of the asset it will add
    public let resultKind: String
    public let tool: String
    public init(command: String, input: JSONValue, lane: Lane, caller: Caller, sources: [AssetSource], timeLimit: Double,
                diskEstimate: Int, resultName: String, resultKind: String, tool: String) {
        self.command = command; self.input = input; self.lane = lane; self.caller = caller; self.sources = sources
        self.timeLimit = timeLimit; self.diskEstimate = diskEstimate; self.resultName = resultName
        self.resultKind = resultKind; self.tool = tool
    }
}

public struct JobStatus: Sendable, Hashable, Codable, Identifiable {
    public let id: Int
    public let request: JobRequest
    public var state: JobState
    public var progress: Double        // 0...1
    public var message: String
    public var metrics: JSONValue
    public var asset: String?          // id of the asset it added
    public var error: CommandError?
    public var log: String             // path relative to the project
    public init(id: Int, request: JobRequest, state: JobState, progress: Double = 0, message: String = "", metrics: JSONValue = .object([:]),
                asset: String? = nil, error: CommandError? = nil, log: String) {
        self.id = id; self.request = request; self.state = state; self.progress = progress; self.message = message
        self.metrics = metrics; self.asset = asset; self.error = error; self.log = log
    }
}

public protocol JobAccess: Sendable {
    /// GPU jobs start as waitingForApproval, whoever asks: the owner wants every training to ask first. Returns at once.
    func enqueue(_ request: JobRequest) async throws -> JobStatus
    func jobs() async throws -> [JobStatus]
    func job(_ id: Int) async throws -> JobStatus
    func cancel(_ id: Int) async throws -> JobStatus
    /// Only for a person: the app, or the CLI at a real terminal.
    func approve(_ id: Int) async throws -> JobStatus
}

/// What a JobRunner is given inside the worker process.
public struct JobRun: Sendable {
    public let request: JobRequest
    /// Source assets by role, already checked against the hashes in the request.
    public let sources: [String: URL]
    /// Write the finished file here.
    public let output: URL
    public let report: @Sendable (_ progress: Double, _ message: String, _ metrics: JSONValue) -> Void
    public let log: @Sendable (String) -> Void
    /// True once cancel or the time limit was reached. Runners must check it often and throw CancellationError.
    public let isStopping: @Sendable () -> Bool
    public init(request: JobRequest, sources: [String: URL], output: URL, report: @escaping @Sendable (Double, String, JSONValue) -> Void,
                log: @escaping @Sendable (String) -> Void, isStopping: @escaping @Sendable () -> Bool) {
        self.request = request; self.sources = sources; self.output = output; self.report = report; self.log = log; self.isStopping = isStopping
    }
}

public struct JobResult: Sendable {
    /// The finished file or folder, inside JobRun.output.
    public let file: URL
    public let result: JSONValue
    public init(file: URL, result: JSONValue) { self.file = file; self.result = result }
}
