import Foundation

/// The one shape every command answers with, in the CLI, MCP and the owner socket.
public struct CommandAnswer: Codable, Sendable, Hashable {
    public var ok: Bool
    public var command: String
    public var result: JSONValue
    public var outputs: [OutputFile]
    public var job: Int?
    public var warnings: [String]
    public var error: CommandError?

    public init(command: String, output: CommandOutput) {
        ok = output.failed == nil; self.command = command; result = output.result; outputs = output.outputs
        job = output.job; warnings = output.warnings; error = output.failed
    }
    public init(command: String, error: CommandError, warnings: [String] = []) {
        ok = false; self.command = command; result = .object([:]); outputs = []
        job = nil; self.warnings = warnings; self.error = error
    }
    /// Any error, turned into a CommandError.
    public init(command: String, failure: any Error) {
        self.init(command: command, error: CommandError(wrapping: failure))
    }

    /// 0 fine, 1 failed, 64 wrong usage.
    public var exitCode: Int32 { ok ? 0 : error?.exitCode ?? 1 }

    /// One JSON object with sorted keys. Never fails: a value JSON can't hold becomes an error answer.
    public func json(pretty: Bool = false) -> Data {
        if let data = try? JSONValue(encoding: self).data(pretty: pretty) { return data }
        let bad = CommandAnswer(command: command, error: CommandError("internal.badAnswer", "The answer holds a number that JSON cannot store."))
        return (try? JSONValue(encoding: bad).data(pretty: pretty)) ?? Data(#"{"ok":false}"#.utf8)
    }
}

extension CommandError {
    public init(wrapping error: any Error) {
        switch error {
        case let e as CommandError: self = e
        case is CancellationError: self = CommandError("command.canceled", "The command was canceled.")
        default: self = CommandError("command.failed", error.localizedDescription)
        }
    }
}
