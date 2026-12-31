import Foundation
import GTCore
import GTShell
import Observation

/// The form of one command, made from its list of inputs.
@MainActor @Observable public final class CommandFormModel: Identifiable {
    public let command: Command
    /// What was typed, by field. An empty field is left out.
    public var text: [String: String] = [:] {
        didSet {
            makeRoom(oldValue)
            guard !faults.isEmpty else { return }
            // A text field that gets the cursor sets its empty text again. That is no change.
            faults = faults.filter { text[$0.key] ?? "" == oldValue[$0.key] ?? "" }
            if faults.isEmpty { problem = nil }
        }
    }
    public var flags: [String: Bool] = [:]
    public private(set) var problem: String?
    /// What is missing or can't be read, by field. It goes when the field changes.
    public private(set) var faults: [String: String] = [:]
    /// The first of these fields after each try, for the cursor. The number makes the same field count again.
    private(set) var stop: Stop?
    struct Stop: Equatable { let field: String, attempt: Int }
    /// What a check or a read command answered.
    public private(set) var answer: CommandAnswer?
    public private(set) var isBusy = false
    public private(set) var wasCheck = false
    @ObservationIgnored let session: ProjectSession
    /// Filled in from Settings, by field.
    @ObservationIgnored private var offered: [String: String] = [:]
    /// The ones of them that another choice rules out now.
    @ObservationIgnored private var withdrawn: Set<String> = []

    /// `preset` is what this form is opened for. It wins over `defaults`, which come from Settings.
    init(command: Command, session: ProjectSession, preset: [String: JSONValue] = [:], defaults: [String: JSONValue] = [:]) {
        self.command = command; self.session = session
        for field in command.input.fields {
            let value = preset[field.name] ?? defaults[field.name] ?? field.defaultValue
            if case .bool = field.kind {
                if let value = value?.boolValue { flags[field.name] = value }
            } else if let value {
                text[field.name] = value.stringValue ?? value.intValue.map(String.init) ?? value.doubleValue.map { "\($0)" } ?? ""
            } else if case .asset = field.kind, field.required {
                text[field.name] = Self.likely(for: field, of: command, front: session.model.asset(session.frontID), among: session.model.assets)
            } else if case .choice(let all) = field.kind, field.required {
                text[field.name] = all.first
            }
        }
        for name in defaults.keys where preset[name] == nil { offered[name] = text[name] }
        makeRoom(nil)
    }

    /// Takes a value from Settings out when a choice rules it out, and puts it back when that choice goes. What the person chose stays.
    private func makeRoom(_ old: [String: String]?) {
        for (name, value) in offered {
            guard let rival = FormDefaults.rival(of: name, in: command) else { continue }
            let now = text[rival.field] ?? ""
            guard old.map({ $0[rival.field] ?? "" }) != now else { continue }
            if rival.rulesOut(now) {
                if text[name] == value { withdrawn.insert(name); text[name] = nil }
            } else if withdrawn.remove(name) != nil, (text[name] ?? "").isEmpty { text[name] = value }
        }
    }

    /// The asset in front when it fits, or else the only one that does.
    static func likely(for field: Field, of command: Command, front: ShellAsset?, among assets: [ShellAsset]) -> String? {
        let tool = String(command.name.prefix { $0 != "." })
        // Fields are named after a kind, such as "light", or after its end: "bake" takes a "lightbake" from light.export.
        // The others, such as "rules", take any asset of the command's own tool.
        let tests: [(ShellAsset) -> Bool] = [{ $0.kind == field.name }, { $0.tool == tool && $0.kind.hasSuffix(field.name) }, { $0.tool == tool }]
        var named = command.name.hasPrefix("asset.") ? assets : []
        for test in tests where named.isEmpty { named = assets.filter(test) }
        if let front, named.contains(front) { return front.id }
        // Commands that only read, such as light.inspect, also take what the tool made.
        if let front, front.tool == tool, command.effect == .read { return front.id }
        return named.count == 1 ? named[0].id : nil
    }

    public var title: String { tr(command.summary) }
    public var isRead: Bool { command.effect == .read }

    /// Turns what was typed into the command's input. When that fails, `faults` has every field that is wrong, and the error is the first one.
    func input() throws -> JSONValue {
        var out: [String: JSONValue] = [:], wrong: [(field: String, words: String)] = []
        for field in command.input.fields {
            if case .bool = field.kind {
                if let flag = flags[field.name] { out[field.name] = .bool(flag) }
                continue
            }
            let typed = (text[field.name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !typed.isEmpty else {
                if field.required { wrong.append((field.name, String(localized: "\(Self.label(field)) is needed."))) }
                continue
            }
            if let range = field.range, let v = Self.number(typed), !range.contains(v) {
                wrong.append((field.name, String(localized: "\(Self.label(field)) must be from \(range.lowerBound.formatted()) to \(range.upperBound.formatted()).")))
                continue
            }
            switch field.kind {
            case .int:
                if let v = Int(typed) ?? Self.number(typed).flatMap(Int.init(exactly:)) { out[field.name] = .int(v) } else { wrong.append((field.name, String(localized: "\(Self.label(field)) must be a whole number."))) }
            case .number:
                if let v = Self.number(typed), v.isFinite { out[field.name] = .number(v) } else { wrong.append((field.name, String(localized: "\(Self.label(field)) must be a number."))) }
            case .list:
                out[field.name] = .array(typed.split(separator: ",").map { .string($0.trimmingCharacters(in: .whitespaces)) }.filter { $0 != "" })
            case .object:
                if let v = try? JSONDecoder().decode(JSONValue.self, from: Data(typed.utf8)), case .object = v { out[field.name] = v } else {
                    wrong.append((field.name, String(localized: "\(Self.label(field)) must be a JSON object.")))
                }
            default: out[field.name] = .string(typed)
            }
        }
        faults = Dictionary(wrong.map { ($0.field, $0.words) }) { first, _ in first }
        if let first = wrong.first {
            stop = Stop(field: first.field, attempt: (stop?.attempt ?? 0) + 1)
            throw CommandError("usage.missing", first.words)
        }
        return .object(out)
    }

    nonisolated static func label(_ field: Field) -> String {
        // For Neural Skin it is a switch for one more file. For Neural Cloth it is the cloth itself.
        if case .bool = field.kind, field.name == "cloth" { return String(localized: "Cloth cache") }
        return tr(AssetFacts.words(field.name))
    }

    /// Reads a number as the hints write it: "1,000" is a thousand where the comma groups digits. Elsewhere a comma is a decimal point.
    static func number(_ typed: String, locale: Locale = .current) -> Double? {
        let mark = locale.groupingSeparator ?? ","
        let groups = "^[-+]?[1-9][0-9]{0,2}(" + NSRegularExpression.escapedPattern(for: mark) + "[0-9]{3})+(?![0-9])"
        let plain = typed.range(of: groups, options: .regularExpression) == nil ? typed : typed.replacing(mark, with: "")
        return Double(plain.replacing(",", with: "."))
    }

    /// The help below a field, unless it only says the label again, as in "The material".
    static func help(_ field: Field) -> String? {
        let text = tr(field.summary), name = label(field)
        return [name, "The " + name].contains { $0.caseInsensitiveCompare(text) == .orderedSame } ? nil : text
    }

    /// A choice as a menu shows it. The help texts name the values as the command line does, so a translation doesn't replace the value.
    static func shown(_ choice: String) -> String {
        let word = tr(choice)
        return word == choice ? choice : "\(word) (\(choice))"
    }

    /// A few commands name their default only in the help: "channel if left out".
    private static func isDefault(_ value: String, of field: Field) -> Bool {
        field.summary.range(of: "(^|[ ;,])" + NSRegularExpression.escapedPattern(for: value) + " if left out", options: .regularExpression) != nil
    }

    /// What a menu shows while the field is left out.
    static func unset(_ field: Field) -> String {
        if case .choice(let all) = field.kind, let value = all.first(where: { isDefault($0, of: field) }) { return String(localized: "Default: \(shown(value))") }
        return String(localized: "Not set")
    }

    /// Where a switch stands while the field is left out. nil when the project decides, which a switch can't show.
    static func untouched(_ field: Field) -> Bool? {
        if isDefault("true", of: field) { return true }
        return isDefault("false", of: field) || !field.summary.contains("if left out") ? false : nil
    }

    /// Checks everything and writes nothing.
    public func check() async { await send(dryRun: true) }

    /// Returns true when the form is finished.
    @discardableResult
    public func run() async -> Bool { await send(dryRun: false) }

    @discardableResult
    private func send(dryRun: Bool) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        defer { isBusy = false }
        problem = nil; answer = nil; wasCheck = dryRun
        do {
            let input = try input()
            if !dryRun, await !session.saveEdits(for: command, input) {
                problem = String(localized: "Your edits could not be saved, so nothing was started.")
                return false
            }
            let answer = await session.run(command.name, input: input, dryRun: dryRun)
            if let error = answer.error { problem = ProjectSession.words(error); return false }
            if !dryRun, case .job = command.effect { session.model.showJobs() }
            // A write shows up in the project. Only answers need reading.
            if !dryRun, !isRead, answer.warnings.isEmpty { return true }
            self.answer = answer
        } catch { problem = ProjectSession.words(error) }
        return false
    }

    /// The answer as rows with a name and a value. Longer parts show how many entries they have. An asset's id turns into its name.
    static func rows(_ value: JSONValue, name asset: (String) -> String = { $0 }) -> [(String, String)] {
        guard case .object(let all) = value else { return AssetFacts.text(value, key: "").map { [("", $0)] } ?? [] }
        // The licenses are shown in full beside the picture.
        return all.keys.sorted().filter { $0 != "licenses" }.flatMap { key -> [(String, String)] in
            let name = tr(AssetFacts.words(key))
            switch all[key] {
            // As the inspector shows them.
            case .object where key == "facts": return AssetFacts.rows(all[key] ?? .null).map { ($0.label, $0.value) }
            case .object(let inner)?: return inner.keys.sorted().compactMap { k in
                // An engine profile says where it was found.
                AssetFacts.text(inner[k], key: k).map { ("\(name): \(tr(AssetFacts.words(k == "from" ? "place" : k)))", $0) }
            }
            // Many things sorted into groups, such as the material presets. The id is what other forms take.
            case .array(let rows)? where !rows.isEmpty && rows.allSatisfy({ $0["category"]?.stringValue != nil }):
                return Dictionary(grouping: rows) { $0["category"]?.stringValue ?? "" }.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.map { group, items in
                    (tr(group), items.compactMap { item in
                        guard let id = item["id"]?.stringValue else { return item["title"]?.stringValue }
                        return item["title"]?.stringValue.map { "\($0) (\(id))" } ?? id
                    }.joined(separator: "\n"))
                }
            case .array(let rows)?:
                let names = rows.compactMap { $0.stringValue ?? $0["name"]?.stringValue ?? $0["id"]?.stringValue }
                return rows.isEmpty ? [] : [(name, names.isEmpty ? rows.count.formatted() : names.prefix(40).joined(separator: ", "))]
            default: return AssetFacts.text(all[key], key: key).map { [(name, key == "asset" ? asset($0) : $0)] } ?? []
            }
        }
    }

    /// The credits for what the answer made or shows. Some licenses ask to show them, so they are never shortened.
    static func credits(_ value: JSONValue) -> [String] {
        guard case .array(let all)? = value["licenses"] else { return [] }
        return all.compactMap { item in item["license"]?.stringValue.map { "\(item["part"]?.stringValue ?? ""): \(tr($0))" } }
    }

    /// The picture a preview command made.
    public var picture: URL? {
        guard let path = answer?.outputs.first(where: { $0.path.lowercased().hasSuffix(".png") })?.path else { return nil }
        return path.hasPrefix("/") ? URL(filePath: path) : session.root.appending(path: path)
    }
}
