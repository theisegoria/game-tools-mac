import Foundation

/// docs/COMMANDS.md, written from the command list.
public struct CommandDocument: Sendable {
    let registry: CommandRegistry
    public init(registry: CommandRegistry) { self.registry = registry }

    public func markdown() -> String {
        var out = """
        # Commands

        Made by `gametools docs commands`. Don't edit it: change the command and run `script/cli_check_docs.sh --write`.

        Each command is the same in the CLI, in MCP and in the app. `asset.list` is `gametools asset list`.
        Every command takes `--project <folder>`, `--json`, `--dry-run` and `--help`. Exit codes: 0 fine, 1 failed, 64 wrong usage.
        \(HelpText.approval)

        """
        var tool = ""
        for command in registry.commands {
            let own = String(command.name.prefix { $0 != "." })
            if own != tool { tool = own; out += "\n## \(tool)\n" }
            out += "\n### \(command.name)\n\n\(command.summary). \(HelpText.rules(command))\n\n`\(HelpText.usage(command))`\n"
            out += table("Input", command.input.fields) + table("Result", command.output.fields)
        }
        return out
    }

    private func table(_ title: String, _ fields: [Field]) -> String {
        guard !fields.isEmpty else { return "" }
        func cell(_ s: String) -> String { s.replacing("|", with: "\\|").replacing("\n", with: " ") }
        let rows = fields.map { "| `\($0.name)` | \(cell($0.summary)) | \(cell(HelpText.details($0))) |" }
        return "\n| \(title) | Meaning | Kind |\n|---|---|---|\n" + rows.joined(separator: "\n") + "\n"
    }

    /// nil when `text` is up to date, otherwise the first line that differs.
    public func firstDifference(from text: String) -> String? {
        let now = markdown()
        guard now != text else { return nil }
        let a = now.split(separator: "\n", omittingEmptySubsequences: false), b = text.split(separator: "\n", omittingEmptySubsequences: false)
        for i in 0..<max(a.count, b.count) where i >= a.count || i >= b.count || a[i] != b[i] {
            return "line \(i + 1): expected \"\(i < a.count ? String(a[i]) : "end")\", found \"\(i < b.count ? String(b[i]) : "end")\""
        }
        return "line ends differ"
    }
}
