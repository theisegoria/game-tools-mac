import Foundation

/// What one `gametools …` line asks for.
public struct ParsedLine: Sendable, Hashable {
    public enum Action: Sendable, Hashable {
        /// No topic, a tool, or a tool and verb.
        case help([String])
        case version
        /// Prints docs/COMMANDS.md.
        case document
        case worker(folder: String)
        case mcp(allowRead: [String], modules: [String]?)
        case command(name: String, input: JSONValue)
    }
    public var action: Action
    public var project: String?
    public var json = false
    public var dryRun = false
}

/// `gametools <tool> <verb> [positionals] [--name value]`. Values are checked later, by the registry.
public struct CommandLineParser: Sendable {
    /// Options every command takes.
    static let reserved: Set<String> = ["project", "json", "dry-run", "help"]
    /// First words that are not tools.
    static let builtIn: Set<String> = ["help", "version", "docs", "worker", "mcp", "export"]

    let registry: CommandRegistry
    public init(registry: CommandRegistry) { self.registry = registry }

    /// Works even when the line cannot be parsed, so that a usage error can still answer in JSON.
    public static func wantsJSON(_ arguments: [String]) -> Bool {
        arguments.prefix { $0 != "--" }.contains("--json")
    }

    /// maxPixel → max-pixel. Both spellings are accepted.
    static func dashed(_ name: String) -> String {
        name.reduce(into: "") { out, c in
            if c.isUppercase { out += "-" + c.lowercased() } else { out.append(c) }
        }
    }

    public func parse(_ arguments: [String]) throws -> ParsedLine {
        var line = ParsedLine(action: .help([]))
        var rest: [String] = []
        var help = false
        var i = 0
        while i < arguments.count {
            let a = arguments[i]
            i += 1
            if a == "--" { rest += arguments[(i - 1)...]; break }
            switch a {
            case "--json": line.json = true
            case "--dry-run": line.dryRun = true
            case "--help", "-h": help = true
            case "--project":
                guard i < arguments.count, !arguments[i].hasPrefix("--") else { throw missingValue("project") }
                line.project = arguments[i]
                i += 1
            case let a where a.hasPrefix("--project="): line.project = String(a.dropFirst("--project=".count))
            default: rest.append(a)
            }
        }
        if line.project?.isEmpty == true { throw missingValue("project") }
        if help || rest.first == "help" {
            line.action = .help(Array(rest.filter { !$0.hasPrefix("-") }.drop { $0 == "help" }.prefix(2)))
            return line
        }
        guard let first = rest.first else {
            throw CommandError("usage.noCommand", "Say what to do.", next: "Run: gametools --help")
        }
        line.action = switch first {
        case "version", "--version": try only(rest, 1, .version)
        case "docs":
            if rest.dropFirst().first == "commands" { try only(rest, 2, .document) }
            else { throw CommandError("usage.unknownCommand", "The only document is \"commands\".", next: "Run: gametools docs commands") }
        case "worker":
            if rest.count == 2 { .worker(folder: rest[1]) } else { throw CommandError("usage.missing", "gametools worker needs one job folder.") }
        case "mcp": try mcp(Array(rest.dropFirst()))
        case "export": try command(["project"] + rest)
        default: try command(rest)
        }
        if line.dryRun, first == "mcp" || first == "worker" {
            throw CommandError("usage.unknownField", "gametools \(first) has no option --dry-run.",
                               next: first == "mcp" ? "The agent asks for a dry run with each command: \"dryRun\": true." : nil)
        }
        return line
    }

    private func only(_ rest: [String], _ count: Int, _ action: ParsedLine.Action) throws -> ParsedLine.Action {
        guard rest.count == count else { throw tooMany(rest[count]) }
        return action
    }

    private func mcp(_ rest: [String]) throws -> ParsedLine.Action {
        var allow: [String] = [], modules: [String]?
        for (name, value) in try Self.split(rest, flags: []).options {
            guard let value, !value.isEmpty else { throw missingValue(name) }
            switch name {
            case "allow-read": allow.append(value)
            case "modules":
                let ids = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                let known = registry.modules.map { $0.descriptor.id }
                if ids.isEmpty { throw missingValue(name) }
                if let bad = ids.first(where: { !known.contains($0) }) {
                    throw CommandError("usage.badChoice", "There is no module \"\(bad)\".", next: "Choose from: \(known.joined(separator: ", ")).")
                }
                modules = (modules ?? []) + ids
            default: throw CommandError("usage.unknownField", "gametools mcp has no option --\(name).", next: "It takes --project, --allow-read and --modules.")
            }
        }
        if let extra = try Self.split(rest, flags: []).positionals.first { throw tooMany(extra) }
        return .mcp(allowRead: allow, modules: modules)
    }

    private func command(_ rest: [String]) throws -> ParsedLine.Action {
        let tool = rest[0]
        let verbs = registry.commands.filter { $0.name.hasPrefix(tool + ".") }.map { String($0.name.dropFirst(tool.count + 1)) }
        guard !verbs.isEmpty else {
            let tools = Set(registry.commands.map { String($0.name.prefix { $0 != "." }) }).sorted()
            throw CommandError("usage.unknownCommand", "There is no tool \"\(tool)\".",
                               next: closest(tool, in: tools).map { "Did you mean \"\($0)\"?" } ?? "Tools: \(tools.joined(separator: ", ")).")
        }
        guard rest.count > 1, !rest[1].hasPrefix("-") else {
            throw CommandError("usage.noVerb", "Say what \(tool) should do.", next: "Choose from: \(verbs.joined(separator: ", ")).")
        }
        guard verbs.contains(rest[1]) else {
            throw CommandError("usage.unknownCommand", "\(tool) has no command \"\(rest[1])\".",
                               next: closest(rest[1], in: verbs).map { "Did you mean \"\($0)\"?" } ?? "Choose from: \(verbs.joined(separator: ", ")).")
        }
        var arguments = Array(rest.dropFirst(2))
        let name = importTarget("\(tool).\(rest[1])", &arguments)
        guard let command = registry.command(name) else { throw CommandError("usage.unknownCommand", "There is no command \"\(name)\".") }
        return .command(name: name, input: try input(command, arguments))
    }

    /// `asset import photo.jpg --as material` means `material import photo.jpg`, unless the file already is a material.
    private func importTarget(_ name: String, _ arguments: inout [String]) -> String {
        guard name == "asset.import", let parts = try? Self.split(arguments, flags: []),
              let kind = parts.options.last(where: { $0.name == "as" })?.value, registry.command("\(kind).import") != nil else { return name }
        let own = registry.assetKinds.first { $0.id == kind }?.fileExtension.lowercased()
        let file = parts.positionals.first ?? parts.options.first { $0.name == "file" }?.value
        let ending = file.map { URL(filePath: $0).pathExtension.lowercased() }
        if let own, ending == own { return name }
        if registry.captures.contains(where: { $0.kind == kind && $0.fileExtension.lowercased() == ending }) { return name }
        var kept: [String] = [], i = 0
        while i < arguments.count {
            if arguments[i] == "--as" { i += 2; continue }
            if !arguments[i].hasPrefix("--as=") { kept.append(arguments[i]) }
            i += 1
        }
        arguments = kept
        return "\(kind).import"
    }

    /// Splits into positionals and options. An option's value may not start with "--" unless written --name=value.
    private static func split(_ arguments: [String], flags: Set<String>) throws -> (positionals: [String], options: [(name: String, value: String?)]) {
        var positionals: [String] = [], options: [(name: String, value: String?)] = []
        var i = 0
        while i < arguments.count {
            let a = arguments[i]
            i += 1
            if a == "--" { positionals += arguments[i...]; break }
            guard a.hasPrefix("--") else { positionals.append(a); continue }
            let body = a.dropFirst(2)
            if let equals = body.firstIndex(of: "=") {
                options.append((String(body[..<equals]), String(body[body.index(after: equals)...])))
            } else if flags.contains(String(body)) || i >= arguments.count || arguments[i].hasPrefix("--") {
                options.append((String(body), nil))
            } else {
                options.append((String(body), arguments[i]))
                i += 1
            }
        }
        return (positionals, options)
    }

    private func input(_ command: Command, _ arguments: [String]) throws -> JSONValue {
        let fields = command.input.fields
        let bools = fields.filter { $0.kind == .bool }.flatMap { [$0.name, Self.dashed($0.name), "no-" + Self.dashed($0.name)] }
        let (positionals, options) = try Self.split(arguments, flags: Set(bools))
        var out: [String: JSONValue] = [:]

        func set(_ field: Field, _ value: JSONValue) throws {
            if case .list = field.kind, let old = out[field.name]?.arrayValue, let new = value.arrayValue {
                out[field.name] = .array(old + new)
            } else if out[field.name] != nil {
                throw CommandError("usage.repeated", "\"\(field.name)\" is given twice.")
            } else {
                out[field.name] = value
            }
        }

        let places = fields.filter { $0.position != nil }.sorted { $0.position! < $1.position! }
        for (i, text) in positionals.enumerated() {
            // A list in the last place takes everything that is left.
            let field = i < places.count ? places[i] : places.last { $0.kind == .list }
            guard let field else { throw tooMany(text) }
            try set(field, Self.value(text, field))
        }
        for (name, text) in options {
            if let field = fields.first(where: { $0.name == name || Self.dashed($0.name) == name }) {
                if field.kind == .bool, text == nil { try set(field, true); continue }
                guard let text else { throw missingValue(name) }
                try set(field, Self.value(text, field))
            } else if let field = fields.first(where: { $0.kind == .bool && "no-" + Self.dashed($0.name) == name }), text == nil {
                try set(field, false)
            } else {
                let names = fields.map { Self.dashed($0.name) }
                throw CommandError("usage.unknownField", "\(command.name) has no option --\(name).",
                                   next: closest(name, in: names).map { "Did you mean --\($0)?" }
                                       ?? "Run: gametools \(command.name.replacing(".", with: " ")) --help")
            }
        }
        return .object(out)
    }

    /// Text that does not fit the field stays text, and the registry then reports the wrong type.
    private static func value(_ text: String, _ field: Field) -> JSONValue {
        func json() -> JSONValue? { try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }
        switch field.kind {
        case .string, .inputPath, .outputPath, .asset, .choice: return .string(text)
        case .int: return Int(text).map(JSONValue.int) ?? .string(text)
        case .number: return Int(text).map(JSONValue.int) ?? Double(text).map(JSONValue.number) ?? .string(text)
        case .bool:
            return switch text.lowercased() { case "true", "yes", "1": true; case "false", "no", "0": false; default: .string(text) }
        case .object: return json() ?? .string(text)
        case .list:
            if text.hasPrefix("["), let v = json() { return v }
            // a,007 → ["a", "007"]. Lists hold names, and a name may look like a number or have a comma. Then JSON helps: ["a,b"].
            return .array(text.split(separator: ",").map { .string(String($0)) })
        }
    }

    private func missingValue(_ name: String) -> CommandError { CommandError("usage.missingValue", "--\(name) needs a value.") }
    private func tooMany(_ text: String) -> CommandError { CommandError("usage.tooMany", "Unexpected \"\(text)\".") }
}
