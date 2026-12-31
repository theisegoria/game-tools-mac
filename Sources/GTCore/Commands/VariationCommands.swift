import Foundation

/// One setting of an asset that can take several values.
public struct VariationSetting: Sendable, Hashable, Identifiable {
    /// As the tool's own command knows it.
    public let name: String
    /// The tool's own words for it, in English. nil when the name says enough.
    public let label: String?
    /// nil for a setting with choices.
    public let range: ClosedRange<Double>?
    public let choices: [String]
    public let isWhole: Bool
    /// What the asset has now. nil when its file doesn't say.
    public let current: JSONValue?
    public var id: String { name }
    public init(name: String, label: String? = nil, range: ClosedRange<Double>?, choices: [String] = [], isWhole: Bool = false, current: JSONValue? = nil) {
        self.name = name; self.label = label; self.range = range; self.choices = choices; self.isWhole = isWhole; self.current = current
    }

    /// A range to start with. The current value is in the middle, unless it is at the end of what the tool allows.
    public var suggested: ClosedRange<Double>? {
        guard let range else { return nil }
        let quarter = (range.upperBound - range.lowerBound) / 4
        let middle = min(max(current?.doubleValue ?? (range.lowerBound + range.upperBound) / 2, range.lowerBound), range.upperBound)
        let room = min(middle - range.lowerBound, range.upperBound - middle)
        var reach = room > 0 ? min(quarter, room) : quarter
        if isWhole { reach = max(1, reach.rounded(.down)) }
        let low = max(range.lowerBound, Self.tidy(middle - reach)), high = min(range.upperBound, Self.tidy(middle + reach))
        return low...max(low, high)
    }

    /// Values at the same distance from each other. Whole numbers that fall together count once.
    public func values(from: Double, to: Double, steps: Int) throws -> [JSONValue] {
        guard steps > 0, from.isFinite, to.isFinite else { throw VariationPlan.wrongCount }
        if let range, let outside = [from, to].first(where: { !range.contains($0) }) {
            throw CommandError("usage.outOfRange", "\"\(name)\" must be \(Field.limit(range.lowerBound).shortText) to \(Field.limit(range.upperBound).shortText). Got \(Field.limit(outside).shortText).")
        }
        var out: [JSONValue] = []
        for i in 0..<min(steps, VariationPlan.limit + 1) {
            let exact = steps == 1 ? from : from + (to - from) * Double(i) / Double(steps - 1)
            let value: JSONValue = isWhole ? .int(Int(exact.rounded())) : .number(Self.tidy(exact))
            if !out.contains(value) { out.append(value) }
        }
        return out
    }

    /// Whether the asset has this value now. Files keep some numbers with fewer digits.
    public func isCurrent(_ value: JSONValue) -> Bool {
        guard let current else { return false }
        if let a = value.doubleValue, let b = current.doubleValue { return abs(a - b) <= max(abs(a), abs(b)) * 1e-4 }
        return value == current
    }

    /// 0.30000000000000004 becomes 0.3.
    static func tidy(_ value: Double) -> Double { (value * 10_000).rounded() / 10_000 }
}

/// Which pictures of an asset to make: one or two settings, each with the values it takes.
public struct VariationPlan: Sendable, Hashable {
    public struct Axis: Sendable, Hashable {
        public let setting: VariationSetting
        public let values: [JSONValue]
        public init(_ setting: VariationSetting, _ values: [JSONValue]) { self.setting = setting; self.values = values }
    }
    public static let limit = 25
    static let wrongCount = CommandError("usage.variationCount", "Variations need 1 to \(limit) combinations.", next: "Use fewer steps or choices.")

    /// The asset's id.
    public let asset: String
    public let axes: [Axis]

    public init(asset: String, axes: [Axis]) throws {
        guard (1...2).contains(axes.count), Set(axes.map(\.setting.name)).count == axes.count else {
            throw CommandError("usage.variationSettings", "Variations need one or two different settings.", next: "Choose other settings.")
        }
        guard axes.allSatisfy({ !$0.values.isEmpty && Set($0.values).count == $0.values.count }),
              axes.reduce(1, { $0 * min($1.values.count, Self.limit + 1) }) <= Self.limit else { throw Self.wrongCount }
        self.asset = asset; self.axes = axes
    }

    /// Every combination. The first setting changes fastest, so a row of a table holds its values.
    public var combinations: [[String: JSONValue]] {
        let first = axes[0]
        guard axes.count == 2 else { return first.values.map { [first.setting.name: $0] } }
        return axes[1].values.flatMap { other in first.values.map { [first.setting.name: $0, axes[1].setting.name: other] } }
    }
}

/// Makes copies of an asset with other settings, with the tool's own command. Nothing here reads or writes a tool's file format.
public enum Variations {
    /// What one kind offers. The numbers and choices come from the tool's commands where they say them.
    private struct Offer: Sendable {
        let name: String
        /// Where the facts of the asset say the current value.
        let fact: [String]
        var label: String?
        /// Only for a tool whose command takes a setting's name as text. Its command checks the value again.
        var range: ClosedRange<Double>?
        var isWhole = false
    }
    private static let offers: [String: [Offer]] = [
        "material": [
            Offer(name: "heightStrength", fact: ["recipe", "height_strength"]), Offer(name: "normalStrength", fact: ["recipe", "normal_strength"]),
            Offer(name: "roughness", fact: ["recipe", "roughness_base"]), Offer(name: "roughnessVariation", fact: ["recipe", "roughness_variation"]),
            Offer(name: "aoStrength", fact: ["recipe", "ao_strength"]), Offer(name: "aoRadius", fact: ["recipe", "ao_radius_pixels"]),
            Offer(name: "metalness", fact: ["recipe", "assigned_metalness"]), Offer(name: "midRelief", fact: ["recipe", "mid_relief_share"]),
            Offer(name: "detailEvenness", fact: ["recipe", "detail_evenness"]), Offer(name: "seamless", fact: ["recipe", "seamless_blend"]),
            Offer(name: "seamlessMode", fact: ["recipe", "seamless_mode"]), Offer(name: "preset", fact: ["recipe", "material_preset"]),
        ],
        "terrain": [
            Offer(name: "relief", fact: ["controls", "relief"], label: "Relief (m)", range: 5...500),
            Offer(name: "rain", fact: ["controls", "rain"], label: "Stream power", range: 0...4),
            Offer(name: "iterations", fact: ["controls", "iterations"], label: "Erosion passes", range: 0...40, isWhole: true),
            Offer(name: "talus", fact: ["controls", "talus"], label: "Talus slope", range: 0...2),
            Offer(name: "ridges", fact: ["controls", "ridges"], label: "Ridge height", range: 0...1.4),
            Offer(name: "featureScale", fact: ["controls", "featureScale"], label: "Feature scale", range: 0.5...2),
            Offer(name: "warp", fact: ["controls", "warp"], label: "Domain warp", range: 0...1),
            Offer(name: "seed", fact: ["controls", "seed"], label: "Landscape seed", range: 0...999, isWhole: true),
            Offer(name: "landform", fact: ["landform"]),
        ],
        "haptic": [
            Offer(name: "gain", fact: ["controls", "gain"], label: "Master gain", range: 0...2),
            Offer(name: "mass", fact: ["controls", "mass"], label: "Mass (kg)", range: 0.05...5),
            Offer(name: "height", fact: ["controls", "height"], label: "Drop height (m)", range: 0...3),
            Offer(name: "stiffness", fact: ["controls", "stiffness"], label: "Stiffness scale", range: 0.1...3),
            Offer(name: "damping", fact: ["controls", "damping"], label: "Damping scale", range: 0.25...3),
            Offer(name: "gamma", fact: ["controls", "gamma"], label: "Response exponent", range: 0.2...2),
            Offer(name: "pan", fact: ["controls", "pan"], label: "Stereo pan", range: -1...1),
        ],
    ]
    public static let kinds: Set<String> = Set(offers.keys)

    /// The settings of an asset that can be varied, with what it has now. `facts` is what its kind's `inspect` says.
    public static func settings(kind: String, facts: JSONValue, commands: [Command]) -> [VariationSetting] {
        guard let tool = Tool(kind, commands) else { return [] }
        let own = commands.filter { $0.name.hasPrefix(kind + ".") }
        return (offers[kind] ?? []).compactMap { offer in
            var current = offer.fact.reduce(Optional(facts)) { $0?[$1] }
            if current == .null { current = nil }
            // Such a tool shows every value it uses. One that isn't there is not used by this asset.
            if tool.takesNames, current == nil { return nil }
            if let range = offer.range { return VariationSetting(name: offer.name, label: offer.label, range: range, isWhole: offer.isWhole, current: current) }
            let field = ([tool.command] + own).lazy.compactMap { $0.input.fields.first { $0.name == offer.name } }.first
            switch field?.kind {
            case .choice(let all): return VariationSetting(name: offer.name, label: offer.label, range: nil, choices: all, current: current)
            case .number, .int: return field?.range.map { VariationSetting(name: offer.name, label: offer.label, range: $0, isWhole: field?.kind == .int, current: current) }
            default: return nil
            }
        }
    }

    /// The command that changes an asset of one kind.
    struct Tool: Sendable {
        let command: Command
        let assetField: String
        /// It takes one setting's name and value at a time, and not each setting as a field.
        let takesNames: Bool
        init?(_ kind: String, _ commands: [Command]) {
            guard kinds.contains(kind), let command = commands.first(where: { $0.name == kind + ".set" }) ?? commands.first(where: { $0.name == kind + ".derive" }),
                  command.effect == .write, command.approval == .never, let field = command.input.fields.first(where: { $0.position == 0 && $0.kind == .asset }) else { return nil }
            self.command = command; assetField = field.name
            takesNames = Set(command.input.fields.map(\.name)).isSuperset(of: ["setting", "value"])
        }
        func inputs(_ settings: [String: JSONValue], asset: String) throws -> [JSONValue] {
            var inputs: [[String: JSONValue]] = [settings]
            if takesNames {
                inputs = try settings.sorted { $0.key < $1.key }.map { name, value in
                    guard let text = value.settingText else { throw CommandError("usage.wrongType", "\"\(name)\" must be a number or a text.") }
                    return ["setting": .string(name), "value": .string(text)]
                }
            }
            // No other files: the settings may come from an agent.
            let check = InputCheck(command: command, projectRoot: nil, allowRead: [])
            return try inputs.map { try check.check(.object($0.merging([assetField: .string(asset)]) { $1 })) }
        }
    }

    /// Copies the asset's file into `folder`, which must be new or empty, and changes the copy. The project is only read.
    /// The result is a project of its own with that one asset, so every command of the tool also works on the copy.
    public static func copy(_ asset: Asset, file: URL, with settings: [String: JSONValue], commands: [Command], in folder: URL) async throws -> VariationCopy {
        let place = folder.appending(path: "Assets/" + file.lastPathComponent)
        try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Preview commands write into it, and expect every project to have it.
        try FileManager.default.createDirectory(at: folder.appending(path: ".gametools"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: file, to: place)
        // Another program may have written it since it was checked, or while it was copied.
        guard try FileHash.sha256(of: place) == asset.sha256 else { throw ProjectStore.changedOutside(asset) }
        let copy = VariationCopy(asset, file: place, root: folder)
        await copy.note(try await change(copy, asset, settings, commands, dryRun: false))
        return copy
    }

    static func change(_ copy: VariationCopy, _ asset: Asset, _ settings: [String: JSONValue], _ commands: [Command], dryRun: Bool) async throws -> [String] {
        guard !settings.isEmpty else { return [] }
        guard let tool = Tool(asset.kind, commands) else { throw cannotVary(asset) }
        var warnings: [String] = []
        for input in try tool.inputs(settings, asset: asset.id) {
            try Task.checkCancellation()
            let output = try await tool.command.run(input, CommandContext(caller: .hand, project: copy, jobs: nil, dryRun: dryRun, allowRead: []))
            for warning in output.warnings where !warnings.contains(warning) { warnings.append(warning) }
        }
        return warnings
    }

    static func cannotVary(_ asset: Asset) -> CommandError {
        CommandError("asset.cannotVary", "\"\(asset.name)\" is a \(asset.kind), which has no variations.", next: "Choose a \(kinds.sorted().joined(separator: ", ")) asset.")
    }
}

/// `asset.vary`. ProjectModule adds it to its list.
public enum VariationCommands {
    public static func commands(with modules: [any ToolModule.Type]) -> [Command] {
        let tools = modules.filter { !($0 is any ModuleAwareModule.Type) }.flatMap { $0.commands }
        return [Command(
            name: "asset.vary", summary: "Make a new asset from another one with some settings changed",
            input: Schema([Field("asset", .asset, "The asset to start from. It stays as it is", required: true, position: 0),
                           Field("name", .string, "The new asset's name", required: true, position: 1),
                           Field("settings", .object, "The new values by setting, such as {\"heightStrength\": 0.4} for a material or {\"rain\": 2} for a terrain", required: true)]),
            output: Schema([Field("id", .string, "The new asset's id"), Field("name", .string, "Its name"), Field("settings", .object, "The values it got")]),
            effect: .write
        ) { input, context in
            let project = try context.requireProject()
            let asset = try await project.asset(input["asset"]?.stringValue ?? "")
            guard Variations.Tool(asset.kind, tools) != nil else { throw Variations.cannotVary(asset) }
            guard case .object(let settings)? = input["settings"], !settings.isEmpty else {
                throw CommandError("usage.nothingToDo", "No setting was given.", next: "Pass at least one setting with its new value.")
            }
            let name = try ProjectPath.cleanName(input["name"]?.stringValue ?? "").name
            switch try await project.state(of: asset) {
            case .missing: throw ProjectStore.missing(asset)
            case .changedOutside: throw ProjectStore.changedOutside(asset)
            case .current, .outOfDate: break
            }
            let file = project.url(of: asset)
            var result: [String: JSONValue] = ["name": .string(name), "settings": .object(settings)]
            if context.dryRun {
                // The tool only checks, so it can look at the real file.
                let warnings = try await Variations.change(VariationCopy(asset, file: file, root: project.root), asset, settings, tools, dryRun: true)
                return CommandOutput(.object(result), warnings: warnings)
            }

            let staging = try await project.stagingFolder()
            defer { try? FileManager.default.removeItem(at: staging) }
            let copy = try await Variations.copy(asset, file: file, with: settings, commands: tools, in: staging)
            let changed = await copy.asset
            // What was known about the asset, such as its licenses, holds for the copy too.
            var origin: [String: JSONValue] = [:]
            for known in [asset.origin?.settings, changed.origin?.settings] { if case .object(let o)? = known { origin.merge(o) { $1 } } }
            origin["setting"] = nil; origin["value"] = nil
            origin["from"] = .string(asset.name)
            origin["settings"] = .object(settings)
            let made = try await project.add(staged: copy.file, name: name, kind: asset.kind, tool: asset.tool,
                                             origin: Origin(command: "asset.vary", settings: .object(origin), sources: asset.origin?.sources ?? []), caller: context.caller)
            let written = try ProjectModule.outputFile(project.url(of: made), path: made.path)
            guard written.sha256 == made.sha256 else { throw CommandError("asset.readBack", "\(made.name) was written, but the file on disk is different.") }
            result.merge(try await ProjectModule.facts(made, project)) { $1 }
            return CommandOutput(.object(result), outputs: [written], warnings: await copy.warnings)
        }]
    }
}

/// A copy of one asset in a folder of its own, for the tool's commands to work on. Nothing in it reaches the real project.
public actor VariationCopy: ProjectAccess {
    public nonisolated let root: URL
    /// The copy. `replace` puts the new content here.
    public nonisolated let file: URL
    public private(set) var asset: Asset
    /// What the tool said while it changed the copy.
    public private(set) var warnings: [String] = []

    init(_ asset: Asset, file: URL, root: URL) {
        self.root = root; self.file = file
        self.asset = Asset(id: asset.id, name: asset.name, kind: asset.kind, tool: asset.tool, path: "Assets/" + file.lastPathComponent, sha256: asset.sha256, origin: asset.origin)
    }

    func note(_ warnings: [String]) { self.warnings = warnings }

    public func assets() -> [Asset] { [asset] }
    public func asset(_ reference: String) throws -> Asset {
        guard reference == asset.id || reference == asset.name else { throw ProjectStore.notFound(reference) }
        return asset
    }
    public func state(of asset: Asset) -> AssetState { .current }
    public nonisolated func url(of asset: Asset) -> URL { file }
    public nonisolated func isAllowed(_ asset: Asset) -> Bool { true }

    public func stagingFolder() throws -> URL {
        let folder = root.appending(path: "Work/" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    public func replace(_ id: String, staged: URL, origin: Origin?, caller: Caller) throws -> Asset {
        guard id == asset.id else { throw ProjectStore.notFound(id) }
        let hash = try FileHash.sha256(of: staged)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: staged, to: file)
        asset.sha256 = hash
        asset.origin = origin
        return asset
    }

    public func publishExport(staged: URL, profile: String, name: String) throws -> [OutputFile] { try publishExport([(staged, name)], profile: profile) }
    public func publishExport(_ items: [(staged: URL, name: String)], profile: String) throws -> [OutputFile] {
        let folder = "Exports/" + profile
        try FileManager.default.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        return try items.map { item in
            let path = folder + "/" + item.name, place = root.appending(path: path)
            try FileManager.default.moveItem(at: item.staged, to: place)
            return try ProjectModule.outputFile(place, path: path)
        }
    }

    // There is one asset and no history.
    private static let onlyCopy = CommandError("asset.onlyCopy", "This is a temporary copy of one asset.")
    public func add(staged: URL, name: String, kind: String, tool: String, origin: Origin?, caller: Caller) throws -> Asset { throw Self.onlyCopy }
    public func link(_ file: URL, name: String, kind: String, tool: String, origin: Origin?, caller: Caller) throws -> Asset { throw Self.onlyCopy }
    public func allowLink(_ id: String, file: URL, caller: Caller, dryRun: Bool) throws -> Asset { throw Self.onlyCopy }
    public func rename(_ id: String, to name: String, caller: Caller) throws -> Asset { throw Self.onlyCopy }
    public func remove(_ id: String, caller: Caller) throws { throw Self.onlyCopy }
    public func acceptOutsideChange(_ id: String, caller: Caller) throws -> Asset { throw Self.onlyCopy }
    public func history() -> [ProjectStep] { [] }
    public func undo(by caller: Caller) -> String? { nil }
    public func redo(by caller: Caller) -> String? { nil }
}

extension JSONValue {
    /// As a tool that takes settings as text reads it.
    fileprivate var settingText: String? {
        switch self {
        case .string(let v): v
        case .int(let v): String(v)
        case .number(let v): "\(v)"
        case .bool(let v): String(v)
        default: nil
        }
    }
}
