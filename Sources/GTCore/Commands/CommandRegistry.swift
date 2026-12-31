import Foundation

/// A module whose commands depend on the other modules. ProjectModule uses it to know every asset kind.
public protocol ModuleAwareModule: ToolModule {
    static func commands(with modules: [any ToolModule.Type]) -> [Command]
}
extension ModuleAwareModule { public static var commands: [Command] { commands(with: []) } }

/// The one list of commands behind the app, the CLI and MCP.
public struct CommandRegistry: Sendable {
    public let modules: [any ToolModule.Type]
    /// Sorted by name.
    public let commands: [Command]
    public let assetKinds: [AssetKind]
    public let jobRunners: [JobRunner]
    public let captures: [CaptureImporter]
    private let index: [String: Command]

    public init(modules: [any ToolModule.Type]) {
        self.modules = modules
        let all = modules.flatMap { ($0 as? any ModuleAwareModule.Type)?.commands(with: modules) ?? $0.commands }
        commands = all.sorted { $0.name < $1.name }
        assetKinds = modules.flatMap { $0.assetKinds }
        jobRunners = modules.flatMap { $0.jobRunners }
        captures = modules.flatMap { $0.captures }
        index = Dictionary(all.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public func command(_ name: String) -> Command? { index[name] }

    /// Commands an agent may see.
    public var agentCommands: [Command] { commands.filter { !$0.personOnly } }

    /// Checks the input and returns it with defaults and true paths. Use it before sending a command to another process,
    /// which does not know this caller's reading rules or working folder.
    public func prepare(_ name: String, input: JSONValue, caller: Caller, projectRoot: URL?, allowRead: [URL]?) throws -> JSONValue {
        guard let command = index[name] else {
            throw CommandError("usage.unknownCommand", "There is no command \"\(name.clipped())\".",
                               next: closest(name, in: Array(index.keys).sorted()).map { "Did you mean \"\($0)\"?" } ?? (caller == .agent ? nil : "Run: gametools --help"))
        }
        if command.personOnly, caller == .agent {
            throw CommandError("approval.personOnly", "Only a person may run \(name).", next: "Ask the person to do it in the app or a terminal.")
        }
        return try InputCheck(command: command, projectRoot: projectRoot, allowRead: allowRead, caller: caller).check(input)
    }

    /// Validates, applies the approval rules and runs. Every failure comes back inside the answer.
    public func run(_ name: String, input: JSONValue, context: CommandContext) async -> CommandAnswer {
        do {
            let checked = try prepare(name, input: input, caller: context.caller, projectRoot: context.project?.root, allowRead: context.allowRead)
            guard let command = index[name] else { throw CommandError("usage.unknownCommand", "There is no command \"\(name)\".") }
            if command.needsProject { _ = try context.requireProject() }
            let asks = Self.needsApproval(command, caller: context.caller)
            if asks, !context.dryRun {
                throw CommandError("approval.required", "\(name) needs a person's approval.", next: "Do it by hand in the Game Tools app.")
            }
            var output = try await command.run(checked, context)
            // One spelling of accented names in every answer, the one the project stores.
            output.outputs = output.outputs.map { OutputFile(path: $0.path.precomposedStringWithCanonicalMapping, size: $0.size, sha256: $0.sha256) }
            if asks { output.warnings.append("Without --dry-run, \(name) needs a person's approval.") }
            return CommandAnswer(command: name, output: output)
        } catch {
            return CommandAnswer(command: name, failure: error)
        }
    }

    /// Jobs are not included: JobAccess.enqueue decides for them.
    /// For `.always` by hand, the app shows its own question before it runs the command.
    static func needsApproval(_ command: Command, caller: Caller) -> Bool {
        if case .job = command.effect { return false }
        return command.approval != .never && caller != .hand
    }

    private static func soundsLikePath(_ f: Field) -> Bool {
        switch f.kind {
        case .inputPath, .outputPath, .bool, .int, .number, .asset, .choice: return false
        case .string, .list, .object: break
        }
        let words = (CommandLineParser.dashed(f.name) + " " + f.summary).lowercased().split { !$0.isLetter }
        return words.contains { ["path", "paths", "folder", "folders", "file", "files"].contains($0) }
    }

    /// Mistakes in the list itself, such as two commands with one name. Empty when all is well.
    /// `plainText` lists text fields, as tool.verb.field, that speak of files but hold no path. Paths in text are never checked.
    public func problems(plainText: Set<String> = []) -> [String] {
        var found: [String] = []
        let allowed = plainText.union(ProjectModule.plainText)
        var seen = Set<String>()
        for c in commands {
            if !seen.insert(c.name).inserted { found.append("\(c.name): defined twice") }
            let parts = c.name.split(separator: ".", omittingEmptySubsequences: false)
            if parts.count != 2 || parts.contains(where: \.isEmpty) { found.append("\(c.name): not tool.verb") }
            if let tool = parts.first, CommandLineParser.builtIn.contains(String(tool)) { found.append("\(c.name): \(tool) is a built-in word") }
            var names = Set<String>()
            for f in c.input.fields {
                if Self.soundsLikePath(f), !allowed.contains("\(c.name).\(f.name)") {
                    found.append("\(c.name): field \(f.name) sounds like a path but is plain \(f.kindName)")
                }
                if !names.insert(f.name).inserted { found.append("\(c.name): field \(f.name) appears twice") }
                if CommandLineParser.reserved.contains(CommandLineParser.dashed(f.name)) { found.append("\(c.name): field \(f.name) is a global option") }
                if f.required, f.defaultValue != nil { found.append("\(c.name): field \(f.name) is required and has a default") }
            }
            let positioned = c.input.fields.filter { $0.position != nil }.sorted { $0.position! < $1.position! }
            if positioned.map({ $0.position! }) != Array(0..<positioned.count) { found.append("\(c.name): positions must run 0, 1, 2…") }
            if let gap = positioned.firstIndex(where: { !$0.required }), positioned[gap...].contains(where: \.required) {
                found.append("\(c.name): a required position follows an optional one")
            }
        }
        for entry in plainText.sorted() where !commands.contains(where: { c in c.input.fields.contains { "\(c.name).\($0.name)" == entry } }) {
            found.append("\(entry): allowed as plain text, but there is no such field")
        }
        for r in jobRunners where index[r.command] == nil { found.append("\(r.command): a job runner without a command") }
        for c in commands { if case .job = c.effect, !jobRunners.contains(where: { $0.command == c.name }) { found.append("\(c.name): a job without a runner") } }
        let kinds = assetKinds.map(\.id)
        if Set(kinds).count != kinds.count { found.append("an asset kind is defined twice") }
        let endings = assetKinds.map { $0.fileExtension.lowercased() }
        for (i, c) in captures.enumerated() {
            if !kinds.contains(c.kind) { found.append(".\(c.fileExtension): makes an unknown kind, \(c.kind)") }
            if endings.contains(c.fileExtension.lowercased()) || captures[..<i].contains(where: { $0.fileExtension.lowercased() == c.fileExtension.lowercased() }) {
                found.append(".\(c.fileExtension): used by two importers")
            }
        }
        return found
    }
}
