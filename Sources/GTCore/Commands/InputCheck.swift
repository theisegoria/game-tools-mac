import Foundation

/// Checks a command's input against its schema and fills in defaults.
struct InputCheck {
    let command: Command
    let projectRoot: URL?
    /// nil means anywhere.
    let allowRead: [URL]?
    var caller = Caller.cli

    func check(_ input: JSONValue) throws -> JSONValue {
        let given: [String: JSONValue]
        switch input {
        case .object(let o): given = o
        case .null: given = [:]
        default: throw CommandError("usage.notAnObject", "The input for \(command.name) must be a JSON object.")
        }
        let fields = command.input.fields
        if let unknown = given.keys.sorted().first(where: { k in !fields.contains { $0.name == k } }) {
            let names = fields.map(\.name)
            let next = names.isEmpty ? "It takes no input." : closest(unknown, in: names).map { "Did you mean \"\($0)\"?" }
                ?? "It takes: \(names.joined(separator: ", "))."
            throw CommandError("usage.unknownField", "\(command.name) has no field \"\(unknown.clipped())\".", next: next)
        }
        var out: [String: JSONValue] = [:]
        for field in fields {
            if let value = given[field.name], value != .null {
                out[field.name] = try check(value, field)
            } else if let value = field.defaultValue {
                out[field.name] = value
            } else if field.required {
                throw CommandError("usage.missing", "\(command.name) needs \"\(field.name)\": \(field.summary).",
                                   next: caller == .agent ? "Its fields: \(fields.map { "\($0.name) (\(HelpText.details($0)))" }.joined(separator: "; "))."
                                       : "Run: gametools \(command.name.replacing(".", with: " ")) --help")
            }
        }
        return .object(out)
    }

    private func check(_ value: JSONValue, _ field: Field) throws -> JSONValue {
        func wrong() -> CommandError {
            CommandError("usage.wrongType", "\"\(field.name)\" must be: \(field.kindName). Got \(value.shortText.clipped(to: 80)).")
        }
        switch field.kind {
        case .string:
            guard value.stringValue != nil else { throw wrong() }
            return value
        case .asset:
            guard let s = value.stringValue, !s.isEmpty else { throw wrong() }
            return value
        case .bool:
            guard value.boolValue != nil else { throw wrong() }
            return value
        case .int:
            guard let n = value.intValue ?? value.doubleValue.flatMap(Int.init(exactly:)) else { throw wrong() }
            try checkRange(Double(n), field)
            return .int(n)
        case .number:
            guard let n = value.doubleValue, n.isFinite else { throw wrong() }
            try checkRange(n, field)
            return value
        case .choice(let choices):
            guard let s = value.stringValue else { throw wrong() }
            guard choices.contains(s) else {
                throw CommandError("usage.badChoice", "\"\(field.name)\" cannot be \"\(s.clipped())\".",
                                   next: "Choose one of: \(choices.joined(separator: ", ")).")
            }
            return value
        case .list:
            guard value.arrayValue != nil else { throw wrong() }
            return value
        case .object:
            guard case .object = value else { throw wrong() }
            return value
        case .inputPath:
            guard let s = value.stringValue, !s.isEmpty else { throw wrong() }
            return .string(try inputPath(s, field))
        case .outputPath:
            guard let s = value.stringValue, !s.isEmpty else { throw wrong() }
            return .string(try outputPath(s, field))
        }
    }

    private func checkRange(_ n: Double, _ field: Field) throws {
        guard let range = field.range, !range.contains(n) else { return }
        throw CommandError("usage.outOfRange", "\"\(field.name)\" must be \(field.rangeText ?? "in range"). Got \(Field.limit(n).shortText).")
    }

    /// The true path, with links and letter case resolved, so what was checked is what gets read.
    private func inputPath(_ path: String, _ field: Field) throws -> String {
        // An agent does not know the server's working folder, so its relative paths start at the project.
        let base = allowRead == nil || path.hasPrefix("/") ? nil : projectRoot
        let url = (base?.appending(path: path) ?? URL(filePath: path)).standardizedFileURL
        guard let real = RealPath.existing(url.path) else {
            // Don't reveal whether something exists outside the allowed folders.
            if !allowed(RealPath.possiblyNew(url.path)) { throw notAllowed(path, field) }
            throw CommandError("usage.fileNotFound", "\"\(field.name)\": there is no file or folder at \(url.path.clipped(to: 1024)).")
        }
        guard allowed(real) else { throw notAllowed(path, field) }
        return real
    }

    private func allowed(_ real: String?) -> Bool {
        guard let allowRead else { return true }
        guard let real else { return false }
        return (allowRead + [projectRoot].compactMap(\.self)).contains { folder in
            RealPath.existing(folder.path).map { RealPath.isInside(real, $0) } ?? false
        }
    }

    private func notAllowed(_ path: String, _ field: Field) -> CommandError {
        CommandError("path.notAllowed", "\"\(field.name)\": \(path.clipped(to: 1024)) is outside the folders this caller may read.",
                     next: "Start the server with --allow-read <folder>.")
    }

    /// Returns a path relative to the project folder.
    private func outputPath(_ path: String, _ field: Field) throws -> String {
        guard let projectRoot, let root = RealPath.existing(projectRoot.path) else {
            throw CommandError("usage.noProject", "\"\(field.name)\" needs an open project.", next: "Pass --project <folder>.")
        }
        let outside = CommandError("path.outsideProject", "\"\(field.name)\": \(path.clipped(to: 1024)) is not inside the project.",
                                   next: "Use a path such as Exports/\(URL(filePath: path).lastPathComponent.clipped(to: 255)).")
        if path.split(separator: "/").contains("..") { throw outside }
        let url = path.hasPrefix("/") ? URL(filePath: path) : URL(filePath: root).appending(path: path)
        // The place comes first, so that nothing is said about files outside the project.
        guard let real = RealPath.possiblyNew(url.path), RealPath.isInside(real, root), real != root else { throw outside }
        let relative = String(decoding: real.utf8.dropFirst(root.utf8.count + 1), as: UTF8.self)
        let top = relative.split(separator: "/").first.map { $0.lowercased() }
        if top == ".gametools" || top == "assets" || relative.lowercased() == "project.json" {
            throw CommandError("path.reserved", "\"\(field.name)\": \(relative) is managed by the project.", next: "Use a path such as Exports/….")
        }
        if FileManager.default.fileExists(atPath: real) {
            throw CommandError("file.exists", "\"\(field.name)\": \(relative) already exists. Nothing is ever replaced.", next: "Choose another name.")
        }
        return relative
    }
}

extension String {
    /// The start of a text from outside, for a message. It counts scalars: one visible character can hold any number of them.
    func clipped(to count: Int = 100) -> String {
        let start = unicodeScalars.prefix(count)
        return start.endIndex == endIndex ? self : String(start) + "…"
    }
}

/// The closest name when it is only a small typo away.
func closest(_ word: String, in names: [String]) -> String? {
    // No name is longer, and a comparison takes as long as both together.
    guard word.utf8.count <= 64 else { return nil }
    func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in a.indices {
            var last = row[0]; row[0] = i + 1
            for j in b.indices {
                let cost = min(last + (a[i] == b[j] ? 0 : 1), row[j] + 1, row[j + 1] + 1)
                last = row[j + 1]; row[j + 1] = cost
            }
        }
        return row[b.count]
    }
    let lower = Array(word.lowercased())
    let best = names.map { ($0, distance(lower, Array($0.lowercased()))) }.min { $0.1 < $1.1 }
    guard let best, best.1 <= max(1, min(3, word.count / 2)) else { return nil }
    return best.0
}
