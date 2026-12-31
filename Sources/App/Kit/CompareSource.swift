import CoreGraphics
import Foundation
import GTCore
import GTShell
import ImageIO

/// The commands that show one map of an asset, and what the two tools call the same map.
struct CompareMaps {
    let command, field: String
    static func of(_ kind: String) -> CompareMaps? {
        switch kind {
        case "material": CompareMaps(command: "material.preview", field: "map")
        case "ntex": CompareMaps(command: "texture.preview", field: "channel")
        default: nil
        }
    }
    /// Material Lab writes "ao" and "bent_normal" where Neural Texture writes "ambientOcclusion" and "bentNormal".
    static func shared(_ name: String) -> String {
        switch name { case "ao": "ambientOcclusion"; case "bent_normal": "bentNormal"; default: name }
    }
    /// The maps in an asset's facts, by their shared name, with the name its own tool uses.
    static func names(_ facts: JSONValue) -> [String: String] {
        let all = facts["maps"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? facts["channels"]?.arrayValue?.compactMap(\.stringValue) ?? []
        return Dictionary(all.map { (shared($0), $0) }) { first, _ in first }
    }
}

/// Keeps what was compared last. An asset's hash is in every key, so a changed one is read again.
@MainActor final class CompareShelf {
    nonisolated static let maxPixel = 1024
    private struct Kept<Value> {
        let most: Int
        private var values: [String: Value] = [:], order: [String] = []
        init(most: Int) { self.most = most }
        mutating func get(_ key: String) -> Value? {
            guard let value = values[key] else { return nil }
            put(key, value)
            return value
        }
        mutating func put(_ key: String, _ value: Value) {
            values[key] = value
            order.removeAll { $0 == key }
            order.append(key)
            while order.count > most { values[order.removeFirst()] = nil }
        }
    }
    private var pictures = Kept<CGImage>(most: 12), facts = Kept<JSONValue>(most: 8), comparisons = Kept<Comparison>(most: 8)

    /// The maps that both have, in the order of the first one's tool.
    func maps(_ a: Asset, _ b: Asset, registry: CommandRegistry, store: ProjectStore) async -> [CompareState.Map] {
        guard let show = CompareMaps.of(a.kind), CompareMaps.of(b.kind) != nil,
              let field = registry.command(show.command)?.input.fields.first(where: { $0.name == show.field }), case .choice(let known) = field.kind else { return [] }
        let first = CompareMaps.names(await read(a, registry, store)), second = CompareMaps.names(await read(b, registry, store))
        return known.map(CompareMaps.shared).filter { first[$0] != nil && second[$0] != nil }
            .map { .init(id: $0, name: tr(AssetFacts.words($0))) }
    }

    /// Runs the tool's own preview command for a map. Like the pictures of the cards, it writes nothing to the log.
    func picture(_ asset: Asset, map: CompareState.Map?, registry: CommandRegistry, context: CommandContext, store: ProjectStore) async -> CGImage? {
        let key = "\(asset.id) \(asset.sha256) \(map?.id ?? "")"
        if let known = pictures.get(key) { return known }
        var made: CGImage?
        if let map, let show = CompareMaps.of(asset.kind) {
            guard let own = CompareMaps.names(await read(asset, registry, store))[map.id], !Task.isCancelled,
                  let field = registry.command(show.command)?.input.fields.first(where: { $0.position == 0 })?.name else { return nil }
            let answer = await registry.run(show.command, input: [field: .string(asset.id), show.field: .string(own), "maxPixel": .int(Self.maxPixel)], context: context)
            guard !Task.isCancelled, answer.ok, let path = answer.outputs.first?.path else { return nil }
            made = await Self.open(store.root.appending(path: path))
        } else if let kind = registry.assetKinds.first(where: { $0.id == asset.kind }) {
            made = await Self.draw(store.url(of: asset), kind)
        }
        guard !Task.isCancelled, let made else { return nil }
        pictures.put(key, made)
        return made
    }

    func differences(_ a: Asset, _ b: Asset, registry: CommandRegistry, context: CommandContext, store: ProjectStore) async -> Comparison {
        // Settings name the sources, and those can get another name.
        let names = [a, b].flatMap { $0.origin?.sources ?? [] }.map(\.asset), known = await store.assets().filter { names.contains($0.id) }.map(\.name)
        let key = ([a.id, a.sha256, b.id, b.sha256] + known).joined(separator: " ")
        if let kept = comparisons.get(key) { return kept }
        do {
            var made: Comparison
            if a.kind == b.kind {
                let found = try await Self.compare(a, b, registry.assetKinds.first { $0.id == a.kind }, store)
                made = CompareText.comparison(found, first: registry.command(a.origin?.command ?? ""), second: registry.command(b.origin?.command ?? ""))
            } else {
                made = Comparison(results: CompareText.size(try await Self.bytes(store.url(of: a)), try await Self.bytes(store.url(of: b))))
                let texture = a.kind == "ntex" ? a : b, material = a.kind == "ntex" ? b : a
                let answer = await registry.run("texture.report", input: ["texture": .string(texture.id), "material": .string(material.id)], context: context)
                if let error = answer.inWords.error { made.problem = tr(error.message) } else { made.closeness = CompareText.closeness(answer.result) }
            }
            // A failure can pass, so it is tried again the next time.
            if !Task.isCancelled, made.problem == nil { comparisons.put(key, made) }
            return made
        } catch { return Comparison(problem: tr(CommandError(wrapping: error).message)) }
    }

    private func read(_ asset: Asset, _ registry: CommandRegistry, _ store: ProjectStore) async -> JSONValue {
        let key = "\(asset.id) \(asset.sha256)"
        if let known = facts.get(key) { return known }
        guard let kind = registry.assetKinds.first(where: { $0.id == asset.kind }), let made = await Self.inspect(store.url(of: asset), kind) else { return .null }
        facts.put(key, made)
        return made
    }

    // Away from the main thread.
    @concurrent private nonisolated static func compare(_ a: Asset, _ b: Asset, _ kind: AssetKind?, _ store: ProjectStore) async throws -> AssetDifferences {
        try await AssetDifferences.between(a, b, kind: kind, in: store)
    }
    @concurrent private nonisolated static func bytes(_ url: URL) async throws -> Int { try AssetDifferences.bytes(at: url) }
    @concurrent private nonisolated static func inspect(_ url: URL, _ kind: AssetKind) async -> JSONValue? { try? kind.inspect(url) }
    @concurrent private nonisolated static func draw(_ url: URL, _ kind: AssetKind) async -> CGImage? {
        (try? kind.preview(url, maxPixel)).flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap(image)
    }
    @concurrent private nonisolated static func open(_ url: URL) async -> CGImage? { CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(image) }
    private nonisolated static func image(_ source: CGImageSource) -> CGImage? {
        CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}

/// The differences in words for people.
enum CompareText {
    /// Fields of a file that hold what a person chose. The others came of it.
    private static let chosen: Set<String> = ["controls", "recipe", "settings", "switches"]

    static func comparison(_ found: AssetDifferences, first: Command?, second: Command?) -> Comparison {
        func isChosen(_ row: AssetDifferences.Row) -> Bool { row.path.first.map { chosen.contains($0.text) } ?? false }
        let settings = found.settings.map { row($0, command: first?.name == second?.name ? first : nil, commands: [first, second]) }
        let size = found.facts.contains { $0.path.first == .field("payloadBytes") } ? [] : size(found.firstBytes, found.secondBytes)
        return Comparison(settings: settings + found.facts.filter(isChosen).map { row($0) }, results: size + found.facts.filter { !isChosen($0) }.map { row($0) })
    }

    static func size(_ a: Int, _ b: Int) -> [Comparison.Row] {
        guard a != b else { return [] }
        func text(_ bytes: Int) -> String { Int64(bytes).formatted(.byteCount(style: .file)) }
        // Two sizes that are nearly the same still aren't.
        let same = text(a) == text(b)
        return [.init(tr(AssetFacts.words("payloadBytes")), same ? Int64(a).formatted(.byteCount(style: .file, includesActualByteCount: true)) : text(a),
                      same ? Int64(b).formatted(.byteCount(style: .file, includesActualByteCount: true)) : text(b))]
    }

    /// `commands` are those that made the first and the second, for the row that names them.
    static func row(_ row: AssetDifferences.Row, command: Command? = nil, commands: [Command?] = []) -> Comparison.Row {
        let field = row.path.count == 1 ? command?.input.fields.first { $0.name == row.path[0].text } : nil
        if row.path == [.field("command")], commands.count == 2 {
            func made(_ side: AssetDifferences.Side, _ by: Command?) -> String { by.map { tr($0.summary) } ?? text(side, key: "command") }
            return .init(String(localized: "Made with"), made(row.first, commands[0]), made(row.second, commands[1]))
        }
        let label = field.map(CommandFormModel.label) ?? row.path.map { step in
            switch step { case .field(let key): tr(AssetFacts.words(joined(key))); case .name(let name): name }
        }.joined(separator: ": ")
        let key = row.path.last { if case .field = $0 { true } else { false } }?.text ?? ""
        var isChoice = false
        if case .choice? = field?.kind { isChoice = true }
        var first = text(row.first, key: key, isChoice: isChoice), second = text(row.second, key: key, isChoice: isChoice)
        // Rounded for reading, two numbers can look the same.
        if first == second, case .value(let a) = row.first, case .value(let b) = row.second, let x = a.doubleValue, let y = b.doubleValue {
            first = exact(x); second = exact(y)
        }
        return .init(label, first, second)
    }
    /// Material Lab writes "height_strength" where the form has "heightStrength".
    private static func joined(_ key: String) -> String {
        let parts = key.split(separator: "_")
        return parts.count < 2 ? key : parts.enumerated().map { $0 == 0 ? String($1) : $1.prefix(1).uppercased() + $1.dropFirst() }.joined()
    }
    private static func exact(_ value: Double) -> String { value.formatted(.number.precision(.significantDigits(1...12))) }

    private static func text(_ side: AssetDifferences.Side, key: String, isChoice: Bool = false) -> String {
        func one(_ value: JSONValue) -> String {
            if isChoice, let word = value.stringValue { return AssetFacts.capital(tr(word)) }
            return AssetFacts.text(value, key: key) ?? "–"
        }
        switch side {
        case .none: return "–"
        case .value(.array(let all)): return all.map(one).joined(separator: ", ")
        case .value(let value): return one(value)
        case .items(let count, nil): return String(localized: "\(count) entries")
        case .items(let count, let different?): return String(localized: "\(count) entries, \(different) different")
        }
    }

    /// The numbers of texture.report at full size.
    static func closeness(_ report: JSONValue) -> [ShellAsset.Fact] {
        func decibels(_ value: JSONValue?) -> String? {
            value?.doubleValue.map { String(localized: "\($0.formatted(.number.precision(.fractionLength(1)))) dB") }
        }
        func small(_ value: JSONValue?) -> String { value?.doubleValue.map { $0.formatted(.number.precision(.significantDigits(1...3))) } ?? "–" }
        var facts: [ShellAsset.Fact] = []
        if let mean = decibels(report["meanPSNR"]) { facts.append(.init(tr("Mean PSNR"), mean)) }
        for row in report["mips"]?.arrayValue?.first?["channels"]?.arrayValue ?? [] {
            guard let name = row["channel"]?.stringValue, let quality = decibels(row["psnr"]) else { continue }
            var text = String(localized: "\(quality), mean error \(small(row["meanError"])), greatest error \(small(row["maxError"]))")
            if let angle = row["angleDegrees"]?.doubleValue {
                text += ", " + Measurement(value: angle, unit: UnitAngle.degrees).formatted(.measurement(width: .narrow, numberFormatStyle: .number.precision(.fractionLength(0...2))))
            }
            facts.append(.init(tr(AssetFacts.words(name)), text))
        }
        if let same = report["sameMaterial"]?.boolValue { facts.append(.init(String(localized: "Material unchanged since training"), same ? String(localized: "Yes") : String(localized: "No"))) }
        return facts
    }
}

extension ProjectSession {
    /// Gives the window what it needs to compare two assets.
    func connectCompare() {
        let shelf = CompareShelf(), compare = model.compare
        compare.mixed = [.init(made: "ntex", source: "material")]
        compare.maps = { [weak self] a, b in
            guard let self, let first = self.comparable(a), let second = self.comparable(b) else { return [] }
            return await shelf.maps(first, second, registry: self.environment.registry, store: self.store)
        }
        compare.picture = { [weak self] row, map in
            guard let self, let asset = self.comparable(row) else { return row.picture }
            return await shelf.picture(asset, map: map, registry: self.environment.registry, context: self.compareContext, store: self.store)
        }
        compare.differences = { [weak self] a, b in
            guard let self, let first = self.comparable(a), let second = self.comparable(b) else {
                return Comparison(problem: String(localized: "One of the two files can't be read now."))
            }
            return await shelf.differences(first, second, registry: self.environment.registry, context: self.compareContext, store: self.store)
        }
    }
    private var compareContext: CommandContext { CommandContext(caller: .hand, project: store, jobs: center) }
    private func comparable(_ row: ShellAsset) -> Asset? {
        guard row.state != .missing, let record = records[row.id], store.isAllowed(record) else { return nil }
        return record
    }
}
