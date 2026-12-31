import Foundation

/// What is different between two assets, without what always is: ids, hashes, dates and the name.
public struct AssetDifferences: Sendable, Hashable {
    /// One part of the way to a value: a field of the tool, or the name of a thing in a list, which nobody translates.
    public enum Step: Sendable, Hashable {
        case field(String), name(String)
        public var text: String { switch self { case .field(let t), .name(let t): t } }
    }
    public enum Side: Sendable, Hashable {
        /// This asset doesn't have it.
        case none
        /// A single value, or a short list of them.
        case value(JSONValue)
        /// A list too long to show. `different` counts the places where the two lists aren't the same, when both have as many.
        case items(Int, different: Int?)
    }
    public struct Row: Sendable, Hashable {
        public let path: [Step]
        public let first, second: Side
        public init(path: [Step], first: Side, second: Side) { self.path = path; self.first = first; self.second = second }
        /// "Maps: albedo: Pixel format"
        public var label: String {
            path.map { step in
                switch step { case .field(let key): AssetDifferences.words(key); case .name(let name): name }
            }.joined(separator: ": ")
        }
    }

    public var facts: [Row] = []
    /// How the two were made. An asset's id in them has become its name.
    public var settings: [Row] = []
    /// Bytes on disk.
    public var firstBytes = 0, secondBytes = 0
    /// What both were made from, by name.
    public var sharedSources: [String] = []
    /// The recorded hashes are equal, so the files are too.
    public var sameContent = false

    /// Reads both files. Call it away from the main thread.
    public static func between(_ first: Asset, _ second: Asset, kind: AssetKind?, in project: any ProjectAccess) async throws -> AssetDifferences {
        var found = AssetDifferences()
        for asset in [first, second] {
            // Asking for the state of a link that isn't allowed is refused, so nothing of it is read.
            guard try await project.state(of: asset) != .missing else { throw CommandError("asset.missing", "The file of \(asset.name) is missing.") }
        }
        found.firstBytes = try bytes(at: project.url(of: first))
        found.secondBytes = try bytes(at: project.url(of: second))
        if let kind {
            let a = try kind.inspect(project.url(of: first))
            try Task.checkCancellation()
            found.facts = rows(a, try kind.inspect(project.url(of: second)), without: ["name", "label", "history"])
        }
        let all = await project.assets()
        let names = Dictionary(all.map { ($0.id, $0.name) }) { first, _ in first }
        found.settings = origins(first.origin, second.origin, names: names)
        let theirs = Set(second.origin?.sources.map(\.asset) ?? [])
        var seen = Set<String>()
        found.sharedSources = (first.origin?.sources ?? []).map(\.asset).filter { theirs.contains($0) && seen.insert($0).inserted }.map { names[$0] ?? "?" }.sorted()
        found.sameContent = first.sha256 == second.sha256
        return found
    }

    /// The size of a file, or of everything in a folder. Links are not followed.
    public static func bytes(at url: URL) throws -> Int {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey]
        let own = try url.resourceValues(forKeys: keys)
        guard own.isDirectory == true else { return own.fileSize ?? 0 }
        guard let inside = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var sum = 0
        for case let file as URL in inside {
            let values = try file.resourceValues(forKeys: keys)
            if values.isRegularFile == true { sum += values.fileSize ?? 0 }
        }
        return sum
    }

    static func origins(_ a: Origin?, _ b: Origin?, names: [String: String]) -> [Row] {
        var rows: [Row] = []
        func side(_ text: String?) -> Side { text.map { $0.isEmpty ? .none : .value(.string($0)) } ?? .none }
        if a?.command != b?.command { rows.append(Row(path: [.field("command")], first: side(a?.command), second: side(b?.command))) }
        // The sources by what they were for, by name. A source that is gone has no name any more.
        func sources(_ origin: Origin?, _ role: String) -> [AssetSource] { origin?.sources.filter { $0.role == role } ?? [] }
        let roles = Set((a?.sources ?? []).map(\.role) + (b?.sources ?? []).map(\.role))
        for role in roles.sorted() {
            let x = sources(a, role), y = sources(b, role)
            guard x.map(\.asset) != y.map(\.asset) else { continue }
            func list(_ all: [AssetSource]) -> String { all.map { names[$0.asset] ?? "?" }.joined(separator: ", ") }
            rows.append(Row(path: [.field(role)], first: side(list(x)), second: side(list(y))))
        }
        func named(_ value: JSONValue) -> JSONValue {
            switch value {
            case .string(let text):
                // Where a person's folders are is nobody's business. The file's own name says enough.
                if let name = names[text] { return .string(name) }
                return text.hasPrefix("/") ? .string((text as NSString).lastPathComponent) : value
            case .array(let all): return .array(all.map(named))
            case .object(let all): return .object(all.mapValues(named))
            default: return value
            }
        }
        // "capture" is the id of a recording, and the roles are above.
        return rows + Self.rows(named(a?.settings ?? .null), named(b?.settings ?? .null), without: roles.union(["name", "capture"]))
    }

    // MARK: Two values

    static let longestList = 8, mostRows = 12

    /// The fields that differ, by name. `hidden` counts only at the top.
    public static func rows(_ a: JSONValue, _ b: JSONValue, without hidden: Set<String> = []) -> [Row] {
        func open(_ value: JSONValue) -> JSONValue {
            guard case .object(let all) = value else { return value }
            return .object(all.filter { !hidden.contains($0.key) })
        }
        return compare(open(a), open(b), [])
    }

    private static func compare(_ a: JSONValue, _ b: JSONValue, _ path: [Step]) -> [Row] {
        if same(a, b) || isNoise(a) && isNoise(b) { return [] }
        switch (a, b) {
        case (.object(let x), .object(let y)): return fields(x, y, path)
        // One of the two has nothing here. What the other has is shown field by field.
        case (.object(let x), .null): return fields(x, [:], path)
        case (.null, .object(let y)): return fields([:], y, path)
        case (.array(let x), .array(let y)): return lists(x, y, path)
        case (.array(let x), .null): return lists(x, [], path)
        case (.null, .array(let y)): return lists([], y, path)
        default: return path.isEmpty ? [] : [Row(path: path, first: side(a), second: side(b))]
        }
    }

    private static func fields(_ x: [String: JSONValue], _ y: [String: JSONValue], _ path: [Step]) -> [Row] {
        Set(x.keys).union(y.keys).filter { !isNoise(key: $0) }.sorted().flatMap { compare(x[$0] ?? .null, y[$0] ?? .null, path + [.field($0)]) }
    }

    private static func lists(_ x: [JSONValue], _ y: [JSONValue], _ path: [Step]) -> [Row] {
        if (x + y).allSatisfy(isSingle), max(x.count, y.count) <= longestList { return [Row(path: path, first: list(x), second: list(y))] }
        if let key = nameKey(x, y) {
            func named(_ all: [JSONValue]) -> [(name: String, value: JSONValue)] { all.map { ($0[key]?.shortText ?? "", $0) } }
            let left = named(x), right = named(y)
            let names = left.map(\.name) + right.map(\.name).filter { name in !left.contains { $0.name == name } }
            let rows = names.flatMap { name -> [Row] in
                let one = left.first { $0.name == name }?.value, two = right.first { $0.name == name }?.value, here = path + [Step.name(name)]
                guard let one, let two else { return [Row(path: here, first: .value(.bool(one != nil)), second: .value(.bool(two != nil)))] }
                return compare(one, two, here)
            }
            // The order alone can differ too. Then no row says so.
            if rows.count <= mostRows { return rows }
        }
        let different = x.count == y.count ? zip(x, y).count { !same($0, $1) } : nil
        func long(_ all: [JSONValue]) -> Side { all.isEmpty ? .none : .items(all.count, different: different) }
        return [Row(path: path, first: long(x), second: long(y))]
    }

    /// The field that tells the things in both lists apart.
    private static func nameKey(_ x: [JSONValue], _ y: [JSONValue]) -> String? {
        ["name", "channel", "map", "part", "mip", "number", "id"].first { key in
            [x, y].allSatisfy { list in
                let names = list.compactMap { $0[key].flatMap { isSingle($0) && $0 != .null && !isNoise($0) ? $0.shortText : nil } }
                return names.count == list.count && Set(names).count == names.count
            }
        }
    }

    private static func side(_ value: JSONValue) -> Side {
        switch value {
        case .null, .string(""): .none
        case .string(let text): .value(.string(text.count > 200 ? text.prefix(200) + "…" : text))
        case .array(let all): all.allSatisfy(isSingle) && all.count <= longestList ? list(all) : .items(all.count, different: nil)
        case .object(let all): .items(all.count, different: nil)
        default: .value(value)
        }
    }
    private static func list(_ all: [JSONValue]) -> Side { all.isEmpty ? .none : .value(.array(all)) }
    private static func isSingle(_ value: JSONValue) -> Bool { switch value { case .array, .object: false; default: true } }

    /// 1 and 1.0 are the same, and so are two numbers that only a different way of rounding tells apart. Nothing and an empty text are too.
    private static func same(_ a: JSONValue, _ b: JSONValue) -> Bool {
        if a == b { return true }
        if let x = a.doubleValue, let y = b.doubleValue { return abs(x - y) <= 1e-9 * max(abs(x), abs(y)) }
        switch (a, b) {
        case (.array(let x), .array(let y)): return x.count == y.count && zip(x, y).allSatisfy { same($0, $1) }
        case (.object(let x), .object(let y)): return Set(x.keys).union(y.keys).allSatisfy { same(x[$0] ?? .null, y[$0] ?? .null) }
        default: return isEmpty(a) && isEmpty(b)
        }
    }
    private static func isEmpty(_ value: JSONValue) -> Bool {
        switch value { case .null, .string(""), .array([]), .object([:]): true; default: false }
    }

    // MARK: Noise

    private static let noise: Set<String> = ["id", "ids", "uuid", "guid", "hash", "hashes", "sha", "sha1", "sha256", "md5", "crc", "crc32", "checksum", "digest",
                                             "date", "dates", "time stamp", "timestamp", "created", "modified", "updated"]
    /// Fields that hold an id, a hash or a date, such as "sourceSHA256", "weights_sha256" or "createdAt".
    static func isNoise(key: String) -> Bool {
        let parts = parts(key).map { $0.lowercased() }
        guard let last = parts.last else { return true }
        return noise.contains(last) || last == "at" && parts.count == 2 && noise.contains(parts[0])
    }
    /// The same by the value, for a field whose name doesn't say it.
    private static func isNoise(_ value: JSONValue) -> Bool {
        guard let text = value.stringValue else { return value == .null }
        if UUID(uuidString: text) != nil { return true }
        if text.count >= 40, text.count % 8 == 0, text.allSatisfy({ $0.isHexDigit }) { return true }
        return text.wholeMatch(of: /\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:?\d{2})/) != nil
    }

    // MARK: Words

    /// "sourceSHA256" is "source" and "SHA256", and "pixel_format" is "pixel" and "format".
    private static func parts(_ key: String) -> [String] {
        var parts: [String] = [""], last: Character = "A"
        for c in key {
            if c == "_" || c == "-" || c == " " || c == "." { parts.append("") }
            else if c.isUppercase, !last.isUppercase { parts.append(String(c)) }
            else { parts[parts.count - 1].append(c) }
            last = c
        }
        return parts.filter { !$0.isEmpty }
    }
    /// "bitsPerTexel" becomes "Bits per texel".
    static func words(_ key: String) -> String {
        let text = parts(key).map { $0.count > 1 && $0 == $0.uppercased() ? $0 : $0.lowercased() }.joined(separator: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

extension AssetDifferences.Side {
    /// For a result: the value itself, or what a long list amounts to.
    var json: JSONValue {
        switch self {
        case .none: .null
        case .value(let value): value
        case .items(let count, let different): .string("\(count) \(count == 1 ? "item" : "items")" + (different.map { ", \($0) different" } ?? ""))
        }
    }
    fileprivate var text: String {
        switch self {
        case .none: "none"
        case .value(.bool(let on)): on ? "yes" : "no"
        case .value(.array(let all)): all.map(\.shortText).joined(separator: ", ")
        case .value(let value): value.shortText
        case .items: json.stringValue ?? ""
        }
    }
}

extension ProjectModule {
    static func compareCommand(_ kinds: Kinds) -> Command {
        Command(name: "asset.compare", summary: "Show what is different between two assets of the same kind",
                input: Schema([Field("asset", .asset, "The first asset's name or id", required: true, position: 0),
                               Field("compareWith", .asset, "The second asset's name or id", required: true, position: 1)]),
                output: Schema([
                    Field("first", .object, "The first asset"), Field("second", .object, "The second asset"),
                    Field("facts", .list, "What differs in the files: label, first, second, and all three in one message"),
                    Field("settings", .list, "What differs in how they were made, in the same form"),
                    Field("bytes", .object, "The size on disk of the first and the second"),
                    Field("sameContent", .bool, "Whether the files are the same"),
                    Field("sharesSource", .bool, "Whether both were made from the same asset"), Field("sharedSources", .list, "The names of what both were made from"),
                ]),
                effect: .read) { input, context in
            let project = try context.requireProject()
            let first = try await project.asset(input["asset"]?.stringValue ?? ""), second = try await project.asset(input["compareWith"]?.stringValue ?? "")
            guard first.id != second.id else { throw CommandError("usage.sameAsset", "Both are \(first.name).", next: "Name two different assets.") }
            guard first.kind == second.kind else {
                throw CommandError("asset.otherKind", "\(first.name) is a \(first.kind), and \(second.name) is a \(second.kind).", next: "Compare two assets of the same kind. asset.list shows them.")
            }
            let kind = kinds.kinds[first.kind]
            let found = try await AssetDifferences.between(first, second, kind: kind, in: project)
            func list(_ rows: [AssetDifferences.Row]) -> JSONValue {
                .array(rows.map { ["label": .string($0.label), "first": $0.first.json, "second": $0.second.json,
                                   "message": .string("\($0.label): \($0.first.text) → \($0.second.text)")] })
            }
            return CommandOutput([
                "first": .object(try await facts(first, project)), "second": .object(try await facts(second, project)),
                "facts": list(found.facts), "settings": list(found.settings),
                "bytes": ["first": .int(found.firstBytes), "second": .int(found.secondBytes)], "sameContent": .bool(found.sameContent),
                "sharesSource": .bool(!found.sharedSources.isEmpty), "sharedSources": .array(found.sharedSources.map(JSONValue.string)),
            ], warnings: kind == nil ? ["No tool here can read the kind \"\(first.kind)\"."] : [])
        }
    }
}
