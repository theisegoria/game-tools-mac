import Darwin
import Foundation

/// A person's yes at a terminal, for the commands that only a person may run on a job or an asset, when no window has the project open.
/// It prevents accidents, such as an agent that types the command in its shell. It is not a security wall:
/// a program can open a terminal of its own and type the answer.
struct TerminalApproval: Sendable {
    let text: String
    /// What the person types for a yes.
    let answer: String
    /// The input with ids in place of names: another asset may get the name while the person reads.
    let input: JSONValue

    /// An agent never gets this far, and a dry run changes nothing.
    static func isNeeded(_ command: Command, caller: Caller, dryRun: Bool) -> Bool {
        caller == .cli && !dryRun && command.personOnly && command.input.fields.contains(where: names)
    }

    private static func names(_ field: Field) -> Bool { field.name == "job" || field.kind == .asset }

    init(_ command: Command, _ input: JSONValue, project: any ProjectAccess, jobs: any JobAccess) async throws {
        var values: [String: JSONValue] = [:]
        if case .object(let given) = input { values = given }
        var lines: [String] = [], answer = command.name
        for field in command.input.fields where Self.names(field) {
            if field.name == "job", let id = values["job"]?.intValue {
                let job = try await jobs.job(id), request = job.request
                let minutes = (request.timeLimit / 60).formatted(.number.precision(.fractionLength(0...1)))
                lines.append("Job \(job.id): \(request.command), makes \(request.resultName)")
                lines.append("Stops after \(minutes) minutes at most. Needs about \(Int64(request.diskEstimate).formatted(.byteCount(style: .file))) of disk.")
                if request.lane == .gpu, let warning = OtherTraining.warning() { lines.append(warning) }
                answer = String(job.id)
            } else if let name = values[field.name]?.stringValue {
                let asset = try await project.asset(name)
                values[field.name] = .string(asset.id)
                lines.append("\(asset.name) (\(asset.kind))" + (asset.isLinked ? ", the file \(asset.path)" : ""))
                answer = asset.name
            }
        }
        if command.name == "asset.allow" { lines.append("Once allowed, this project may read this file on this Mac at any time, for agents too.") }
        self.answer = Self.plain(answer)
        self.input = .object(values)
        text = Self.plain("\(command.name): \(command.summary)") + "\n" + lines.map(Self.plain).joined(separator: "\n") + "\nType \(self.answer) to go on: "
    }

    /// `ask` gives nil when nobody is at a terminal.
    func check(_ name: String, _ ask: (@Sendable (String) -> String?)?) throws {
        guard let typed = ask?(text) else {
            throw CommandError("approval.required", "\(name) needs a person's approval.", next: "Open the project in Game Tools and approve it there.")
        }
        guard typed.trimmingCharacters(in: .whitespacesAndNewlines) == answer else {
            throw CommandError("approval.declined", "Not approved. Nothing was changed.")
        }
    }

    /// A name from a project file could hold codes that hide or change what the terminal shows.
    private static func plain(_ text: String) -> String { HumanText.inLine(text) }
}

public enum Terminal {
    /// Shows a question and returns the line that was typed. nil when input or output is not a terminal, and then nothing is shown.
    public static func ask(_ question: String, input: Int32 = STDIN_FILENO, output: Int32 = STDOUT_FILENO) -> String? {
        guard isatty(input) == 1, isatty(output) == 1 else { return nil }
        // Only what is typed after the question is an answer to it.
        tcflush(input, TCIFLUSH)
        var rest = Data(question.utf8)[...]
        while !rest.isEmpty {
            let n = rest.withUnsafeBytes { write(output, $0.baseAddress, $0.count) }
            if n < 0 { if errno == EINTR { continue }; return nil }
            rest = rest.dropFirst(n)
        }
        var line: [UInt8] = [], byte: UInt8 = 0
        while line.count < 4096 {
            let n = read(input, &byte, 1)
            if n < 0, errno == EINTR { continue }
            guard n == 1, byte != UInt8(ascii: "\n") else { break }
            line.append(byte)
        }
        return String(decoding: line, as: UTF8.self)
    }
}
