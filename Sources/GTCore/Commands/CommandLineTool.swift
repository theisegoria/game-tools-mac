import Foundation

/// The body of `gametools`, apart from the process itself, so tests can run it.
public struct CommandLineTool: Sendable {
    public struct Hooks: Sendable {
        public var out: @Sendable (Data) -> Void
        public var err: @Sendable (Data) -> Void
        /// Shows the question and returns what the person typed. nil when this is not a real terminal.
        public var ask: @Sendable (String) -> String?
        public var worker: @Sendable (URL, [JobRunner]) async -> Int32
        /// The project, folders it may read and modules to list.
        public var mcp: @Sendable (_ host: CommandHost, _ allowRead: [URL], _ modules: [String]?) async -> Int32
        public init(out: @escaping @Sendable (Data) -> Void, err: @escaping @Sendable (Data) -> Void, ask: @escaping @Sendable (String) -> String?,
                    worker: @escaping @Sendable (URL, [JobRunner]) async -> Int32,
                    mcp: @escaping @Sendable (_ host: CommandHost, _ allowRead: [URL], _ modules: [String]?) async -> Int32) {
            self.out = out; self.err = err; self.ask = ask; self.worker = worker; self.mcp = mcp
        }
    }

    let registry: CommandRegistry
    let executable: URL
    let folder: URL
    let environment: [String: String]
    let hooks: Hooks
    /// See CommandRegistry.problems.
    let plainText: Set<String>

    public init(registry: CommandRegistry, executable: URL, folder: URL = URL(filePath: FileManager.default.currentDirectoryPath),
                environment: [String: String] = ProcessInfo.processInfo.environment, plainText: Set<String> = [], hooks: Hooks) {
        self.registry = registry; self.executable = executable; self.folder = folder; self.environment = environment; self.hooks = hooks
        self.plainText = plainText
    }

    /// Returns the exit code.
    public func run(_ arguments: [String]) async -> Int32 {
        let json = CommandLineParser.wantsJSON(arguments)
        do {
            let line = try CommandLineParser(registry: registry).parse(arguments)
            switch line.action {
            case .help(let topic): return say("help", key: "text", try HelpText(registry: registry).page(topic) + "\n", json)
            case .document:
                let problems = registry.problems(plainText: plainText) + MCPServer(registry: registry, execute: { name, _ in CommandAnswer(command: name, output: CommandOutput()) }).problems()
                guard problems.isEmpty else { throw CommandError("list.mistakes", "The command list has mistakes:\n" + problems.joined(separator: "\n")) }
                return say("docs.commands", key: "markdown", CommandDocument(registry: registry).markdown(), json)
            case .version: return version(json)
            case .worker(let folder): return await hooks.worker(URL(filePath: folder), registry.jobRunners)
            case .mcp(let allowRead, let modules):
                let project = try served(line.project)
                let folders = try allowRead.map { path in
                    guard let real = RealPath.existing(URL(filePath: path).path) else { throw CommandError("usage.fileNotFound", "--allow-read: there is no folder at \(path).") }
                    return URL(filePath: real)
                }
                let host = CommandHost(registry: registry, project: project, allowRead: folders, workerExecutable: executable)
                return await hooks.mcp(host, folders, modules)
            case .command(let name, let input):
                return show(await command(name, input, line), json)
            }
        } catch {
            return show(CommandAnswer(command: "", failure: error), json)
        }
    }

    private func command(_ name: String, _ input: JSONValue, _ line: ParsedLine) async -> CommandAnswer {
        let host = CommandHost(registry: registry, project: line.project.map { URL(filePath: $0) } ?? around(), workerExecutable: executable)
        return await host.execute(name, input: input, caller: .cli, dryRun: line.dryRun, ask: hooks.ask)
    }

    /// The project that `gametools mcp` works in. It is looked for now: a client shows a server that stops at the start,
    /// but with a wrong folder every single command would fail later.
    private func served(_ given: String?) throws -> URL {
        let next = "Pass --project <folder> with a folder that has a project.json."
        if let given {
            let url = URL(filePath: given).standardizedFileURL
            guard Self.isProject(url) else { throw CommandError("usage.noProject", "There is no project in \(url.path): it has no project.json.", next: next) }
            return url
        }
        let named = environment["CLAUDE_PROJECT_DIR"].flatMap { $0.isEmpty ? nil : URL(filePath: $0).standardizedFileURL }
        if let named, Self.isProject(named) { return named }
        if let found = around() { return found }
        let here = "\(folder.standardizedFileURL.path) or a folder above it"
        throw CommandError("usage.noProject", "gametools mcp needs a project. There is no project.json in \(named.map { "\($0.path) (CLAUDE_PROJECT_DIR), " } ?? "")\(here).", next: next)
    }

    private static func isProject(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.appending(path: "project.json").path) }

    /// The nearest folder at or above the current one that holds a project.json.
    private func around() -> URL? {
        var url = folder.standardizedFileURL
        while true {
            if Self.isProject(url) { return url }
            guard url.pathComponents.count > 1 else { return nil }
            url = url.deletingLastPathComponent().standardizedFileURL
        }
    }

    private func version(_ json: Bool) -> Int32 {
        let rows = registry.modules.map { $0.descriptor }
        let result: JSONValue = ["modules": .array(rows.map {
            ["id": .string($0.id), "name": .string($0.name), "version": .string($0.toolVersion), "license": .string($0.license),
             "licenseNotes": .array($0.licenseNotes.map(JSONValue.string))]
        })]
        if json { return show(CommandAnswer(command: "version", output: CommandOutput(result)), true) }
        let text = rows.map { m in (["\(m.name) \(m.toolVersion) (\(m.license))"] + m.licenseNotes.map { "  " + $0 }).joined(separator: "\n") }
        hooks.out(Data((text.joined(separator: "\n") + "\n").utf8))
        return 0
    }

    private func say(_ command: String, key: String, _ text: String, _ json: Bool) -> Int32 {
        if json { return show(CommandAnswer(command: command, output: CommandOutput([key: .string(text)])), true) }
        hooks.out(Data(text.utf8))
        return 0
    }

    private func show(_ answer: CommandAnswer, _ json: Bool) -> Int32 {
        if json {
            hooks.out(answer.json() + Data("\n".utf8))
        } else {
            let text = HumanText(answer)
            if !text.out.isEmpty { hooks.out(Data(text.out.utf8)) }
            if !text.err.isEmpty { hooks.err(Data(text.err.utf8)) }
        }
        return answer.exitCode
    }
}
