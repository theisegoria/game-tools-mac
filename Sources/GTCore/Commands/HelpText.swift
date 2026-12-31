import Foundation

/// Help pages, written from the command list.
public struct HelpText: Sendable {
    let registry: CommandRegistry
    public init(registry: CommandRegistry) { self.registry = registry }

    /// An empty topic gives the overview; one word a tool; two words a command.
    public func page(_ topic: [String]) throws -> String {
        guard let tool = topic.first else { return overview() }
        if tool == "export" { return try page(["project", "export"]) }
        if tool == "mcp" { return server() }
        let commands = registry.commands.filter { $0.name.hasPrefix(tool + ".") }
        if commands.isEmpty {
            if CommandLineParser.builtIn.contains(tool) { return overview() }
            throw CommandError("usage.unknownCommand", "There is no tool \"\(tool)\".", next: "Run: gametools --help")
        }
        guard topic.count > 1 else { return list(commands) }
        guard let command = registry.command("\(tool).\(topic[1])") else {
            throw CommandError("usage.unknownCommand", "\(tool) has no command \"\(topic[1])\".", next: "Run: gametools \(tool) --help")
        }
        return page(command)
    }

    public func overview() -> String {
        """
        gametools <tool> <verb> [values] [--name value]

        \(list(registry.commands))

          version           Tool versions and licenses
          docs commands     Print this list as a document
          mcp               Serve these commands to an agent over standard input and output
                            [--allow-read <folder>]... [--modules a,b]. More: gametools mcp --help

        Every command also takes:
          --project <folder>  The project. Otherwise the one around the current folder
          --json              Print one JSON answer
          --dry-run           Check everything and write nothing
          --help              Explain a tool or command

        Exit codes: 0 fine, 1 failed, 64 wrong usage.

        \(Self.approval)
        """
    }

    /// `gametools mcp --help`. docs/CONNECT.md says the same at more length.
    private func server() -> String {
        var tools: [String] = []
        for module in registry.modules where module.descriptor.id != ProjectModule.descriptor.id { tools.append(module.descriptor.id) }
        return """
            gametools mcp [--project <folder>] [--allow-read <folder>]... [--modules <a,b>]

            Serve the commands to an agent over standard input and output. The agent's program starts it and ends it.
            docs/CONNECT.md shows how to set that up.

            Options:
              --project <folder>     The project, a folder with a project.json. Otherwise the folder in CLAUDE_PROJECT_DIR,
                                     then the one around the current folder. Without a project it does not start
              --allow-read <folder>  A folder outside the project that the agent may read. Repeat it for more folders
              --modules <a,b>        Offer only these tools, and always the asset, job and project commands.
                                     With 40 commands or fewer, the agent sees each one as a tool of its own; with more it searches for them.
                                     Tools: \(tools.sorted().joined(separator: ", "))

            The agent asks for a dry run with each command: "dryRun": true.

            A GPU job waits until a person approves it: in the app, or with gametools job approve <number> in a terminal.
            Other commands that need approval are refused, and the app then asks the person if it has the project open.
            \(Self.approval)
            """
    }

    /// Also in docs/COMMANDS.md.
    static let approval = """
        Approval prevents accidents. It is not a security wall: a program with full access to this account could work around it,
        for example by typing the answer into a terminal of its own.
        """

    private func list(_ commands: [Command]) -> String {
        let width = (commands.map(\.name.count).max() ?? 0) + 2
        return commands.map { "  " + $0.name.replacing(".", with: " ").padding(toLength: width, withPad: " ", startingAt: 0) + $0.summary }
            .joined(separator: "\n")
    }

    func page(_ command: Command) -> String {
        var lines = [Self.usage(command), "", command.summary + "."]
        if !command.input.fields.isEmpty {
            lines += ["", "Input:"]
            let names = command.input.fields.map { ($0.position == nil ? "--" : "") + $0.name }
            let width = (names.map(\.count).max() ?? 0) + 2
            for (field, name) in zip(command.input.fields, names) {
                lines.append("  " + name.padding(toLength: width, withPad: " ", startingAt: 0) + field.summary + ". " + Self.details(field))
            }
        }
        if !command.output.fields.isEmpty {
            lines += ["", "Result:"] + command.output.fields.map { "  \($0.name): \($0.summary) (\($0.kindName))" }
        }
        lines += ["", Self.rules(command)]
        return lines.joined(separator: "\n")
    }

    static func usage(_ command: Command) -> String {
        var parts = ["gametools " + command.name.replacing(".", with: " ")]
        let fields = command.input.fields
        for f in fields.filter({ $0.position != nil }).sorted(by: { $0.position! < $1.position! }) {
            parts.append(f.required ? "<\(f.name)>" : "[\(f.name)]")
        }
        for f in fields where f.position == nil {
            let text = f.kind == .bool ? "--\(f.name)" : "--\(f.name) <\(f.name)>"
            parts.append(f.required ? text : "[\(text)]")
        }
        return parts.joined(separator: " ")
    }

    /// "whole number, 1 to 1024, default 512"
    static func details(_ field: Field) -> String {
        var parts = [field.kindName]
        if let range = field.rangeText { parts.append(range) }
        if field.required { parts.append("required") }
        if let value = field.defaultValue { parts.append("default \(value.shortText)") }
        return parts.joined(separator: ", ")
    }

    /// What it touches and who may run it.
    static func rules(_ command: Command) -> String {
        let effect = switch command.effect {
        case .read: "Only reads."
        case .write: "Writes files."
        case .job(.cpu): "Starts a job and returns its number."
        case .job(.gpu): "Starts a GPU job and returns its number."
        case .device: "Makes sound or drives hardware."
        case .network: "Uses the network."
        }
        let who: String
        if TerminalApproval.isNeeded(command, caller: .cli, dryRun: false) {
            let word = command.input.fields.contains { $0.name == "job" } ? "job's number" : "asset's name"
            who = " Only a person may run it: the open window asks. Without one, the terminal asks for the \(word)."
        } else if command.personOnly { who = " Only a person may run it." }
        else if case .job(.gpu) = command.effect { who = " From the CLI or an agent, it waits for a person's approval." }
        else if command.approval != .never { who = " From the CLI or an agent, it needs a person's approval." }
        else { who = "" }
        return effect + who + (command.needsProject ? "" : " Needs no project.")
    }
}
