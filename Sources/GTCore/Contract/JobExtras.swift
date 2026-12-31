import Foundation

/// For what a run writes after its main result is on disk and complete. From then on nothing may cost the run: no stop, no time limit
/// that is reached late, and no error in a file that the result can do without.
///
/// The runner returns the main result in every case. After a late cancel the worker still says "canceled", and keeps the files.
public final class JobExtras {
    private let run: JobRun
    /// One sentence for each thing that is missing. They go into the job's result, and into its log.
    public private(set) var warnings: [String] = []

    public init(_ run: JobRun) { self.run = run }

    /// Writes `what` to `url`, or notes that it is missing and removes what was half written. Returns whether it is there.
    @discardableResult
    public func write(_ what: String, to url: URL, _ body: () throws -> Void) -> Bool {
        do {
            if run.isStopping() { throw CancellationError() }
            try body()
            return true
        } catch {
            try? FileManager.default.removeItem(at: url)
            missing(what, error)
            return false
        }
    }

    /// Notes that `what` is missing. The tools' own errors after a stop only say that they were stopped.
    public func missing(_ what: String, _ error: any Error, because text: String? = nil) {
        note(Self.missingWarning(what, run.isStopping() || error is CancellationError ? nil : text ?? error.localizedDescription))
    }

    private static func missingWarning(_ what: String, _ why: String?) -> String {
        guard let why else { return "\(what) is missing: the job was stopped" }
        return "\(what) is missing: \(why)"
    }

    public func note(_ warning: String) {
        warnings.append(warning)
        run.log("Warning: \(warning)")
    }

    /// The job's result with the warnings, when there are some.
    public func result(_ facts: [String: JSONValue]) -> JSONValue {
        warnings.isEmpty ? .object(facts) : .object(facts.merging(["warnings": .array(warnings.map(JSONValue.string))]) { $1 })
    }

    /// Reads a finished file back. A stop cancels the runner's task, and the tools' own code notices that, so this runs outside it.
    public static func unstopped<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: Task.currentPriority) { try body() }.value
    }
}
