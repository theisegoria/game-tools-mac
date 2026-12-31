import CoreGraphics
import Foundation
import GTCore
import GTShell
import ImageIO

/// What the inspector shows about one asset, read away from the main thread.
struct AssetDetails: Sendable {
    var facts: JSONValue
    var picture: CGImage?

    /// Reads the file. A file that can't be read gives no facts and no picture.
    static func read(_ url: URL, kind: AssetKind, maxPixel: Int = 512) -> AssetDetails {
        var details = AssetDetails(facts: (try? kind.inspect(url)) ?? .null)
        if let data = try? kind.preview(url, maxPixel), let source = CGImageSourceCreateWithData(data as CFData, nil) {
            details.picture = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        return details
    }
}

enum AssetFacts {
    /// Facts people look for first. The others follow by name.
    private static let labels: [(key: String, label: String)] = [
        ("size", "Size"), ("rules", "Rules"), ("maps", "Maps"), ("channels", "Channels"), ("payloadBytes", "Size on disk"),
        ("bitsPerTexel", "Bits per texel"), ("density", "Density"), ("mips", "Mip levels"), ("contacts", "Contacts"), ("materials", "Materials"),
        ("normals", "Normals"), ("formatVersion", "Format version"), ("problems", "Problems"),
    ]
    /// Too long, or shown elsewhere.
    private static let hidden: Set<String> = ["name", "label", "recipe", "seams", "controls", "bench", "hiddenWidth", "algorithm"]

    static func rows(_ facts: JSONValue) -> [ShellAsset.Fact] {
        guard case .object(let all) = facts else { return [] }
        var rows: [ShellAsset.Fact] = []
        for (key, label) in labels { if let text = text(all[key], key: key) { rows.append(.init(tr(label), text)) } }
        for key in all.keys.sorted() where !hidden.contains(key) && !labels.contains(where: { $0.key == key }) {
            if let text = text(all[key], key: key) { rows.append(.init(tr(words(key)), text)) }
        }
        if let steps = all["history"]?["steps"]?.intValue, steps > 0 { rows.append(.init(tr("History steps"), steps.formatted())) }
        return rows
    }

    /// What tells assets apart at a glance. A format's version or a "no" doesn't.
    static func caption(_ facts: JSONValue) -> String? {
        guard case .object(let all) = facts else { return nil }
        if let size = text(all["size"], key: "size") { return size }
        if case .array(let rules)? = all["rules"] { return rules.isEmpty ? String(localized: "No rules") : String(localized: "\(rules.count) rules") }
        if case .array(let maps)? = all["maps"] { return maps.isEmpty ? String(localized: "No maps") : String(localized: "\(maps.count) maps") }
        return nil
    }

    static func text(_ value: JSONValue?, key: String) -> String? {
        if let number = value?.doubleValue {
            switch key {
            case "timeLimit", "duration":
                return Measurement(value: number, unit: UnitDuration.seconds).formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0...2))))
            case "progress": return number.formatted(.percent.precision(.fractionLength(0)))
            case "diskEstimate": return Int64(number).formatted(.byteCount(style: .file))
            default: break
            }
        }
        switch value {
        case .string(let v):
            switch (key, v) {
            case (_, ""): return nil
            // One way to say yes, whether it was stored as a word or as a switch.
            case ("name", _): return v
            case (_, "yes"): return String(localized: "Yes")
            case (_, "no"): return String(localized: "No")
            case (_, "unknown"): return String(localized: "Unknown")
            case ("state", "current"): return String(localized: "Up to date")
            case ("state", "outOfDate"): return String(localized: "Out of date")
            case ("state", "changedOutside"): return String(localized: "Changed in another app")
            case ("state", "missing"): return String(localized: "Missing")
            case ("state", "notAllowed"): return String(localized: "Not allowed yet")
            // The name of the channel to a game, and not a word.
            case ("channel", "preview"): return v
            // Words from a fixed list. Names of files and animations stay as they are.
            case ("channel", _), ("density", _), ("emotion", _), ("kind", _), ("landform", _), ("language", _), ("map", _), ("network", _), ("state", _), ("view", _), ("what", _),
                 (_, "built-in"), (_, "built-in room"), (_, "the tool's sample line"), (_, "Sample arm"): return capital(tr(v))
            default:
                // The commands give times as 2026-05-01T09:30:00Z.
                guard v.hasSuffix("Z"), let date = try? Date(v, strategy: .iso8601) else { return v }
                return date.formatted(date: .abbreviated, time: .shortened)
            }
        case .int(let v):
            if key == "size" { let side = v.formatted(.number.grouping(.never)); return "\(side) × \(side)" }
            return key.hasSuffix("Bytes") || key == "bytes" ? Int64(v).formatted(.byteCount(style: .file)) : v.formatted()
        case .number(let v):
            // A small loss is not zero.
            return abs(v) < 1 ? v.formatted(.number.precision(.significantDigits(1...3))) : v.formatted(.number.precision(.fractionLength(0...2)))
        case .bool(let v): return v ? String(localized: "Yes") : String(localized: "No")
        case .array(let v): return v.isEmpty ? nil : v.count.formatted()
        default: return nil
        }
    }

    /// "valley" becomes "Valley". A name with a spelling of its own, such as "glTF", keeps it.
    static func capital(_ word: String) -> String { spelled.values.contains(where: word.hasPrefix) ? word : word.prefix(1).uppercased() + word.dropFirst() }

    /// How an asset was made, in words. An asset's id in the settings becomes its name, and a path its last part.
    static func origin(_ origin: Origin, command: Command?, name: (String) -> String?) -> ShellAsset.Origin {
        func shown(_ value: JSONValue, _ key: String) -> String? {
            if case .array(let all) = value {
                let parts = all.compactMap { shown($0, key) }
                return parts.isEmpty ? nil : parts.count == all.count && parts.count <= 12 ? parts.joined(separator: ", ") : all.count.formatted()
            }
            guard let text = value.stringValue else { return text(value, key: key) }
            if let known = name(text) { return known }
            if text.hasPrefix("/") { return (text as NSString).lastPathComponent }
            return command?.input.fields.first { $0.name == key }.flatMap { if case .choice = $0.kind { capital(tr(text)) } else { nil } } ?? self.text(value, key: key)
        }
        var settings: [ShellAsset.Fact] = []
        if case .object(let all) = origin.settings {
            // In the order of the form, then the rest by name. What the sources already say is left out.
            let fields = command?.input.fields ?? [], roles = Set(origin.sources.map(\.role))
            let keys = fields.map(\.name).filter { all[$0] != nil } + all.keys.sorted().filter { key in !fields.contains { $0.name == key } }
            for key in keys where !roles.contains(key) {
                let label = fields.first { $0.name == key }.map(CommandFormModel.label) ?? tr(words(key))
                if case .object(let inner)? = all[key] {
                    for k in inner.keys.sorted() { if let value = inner[k].flatMap({ shown($0, k) }) { settings.append(.init("\(label): \(tr(words(k)))", value)) } }
                } else if let value = all[key].flatMap({ shown($0, key) }) { settings.append(.init(label, value)) }
            }
        }
        return ShellAsset.Origin(command: origin.command, summary: command.map { tr($0.summary) } ?? "", settings: settings,
                                 roles: Dictionary(origin.sources.map { ($0.asset, tr(words($0.role))) }) { first, _ in first })
    }

    /// Names that say too little alone, or whose word has another meaning in a tool's text.
    private static let special = [
        // It says why something failed. The tools' charts mean a measured difference by "Error".
        "error": "Failure",
        "active": "Unfinished only", "as": "Kind", "cap": "Most boxes", "from": "Copy from", "level": "Box level", "measure": "Compare every frame", "what": "Contents",
        "bytes": "File size", "fileBytes": "File size", "memoryBytes": "Memory", "payloadBytes": "Size on disk", "rejected": "Updates lost", "root": "Folder",
        // Kinds of asset, which project.info counts.
        "face": "Face animation", "haptic": "Haptic rules", "lightbake": "Light bake", "motionrun": "Motion training", "ntex": "Neural texture",
        "skintraining": "Skin training", "terrain-model": "Terrain model", "voxelbake": "Voxel bake",
    ]
    /// Short forms and names with a spelling of their own.
    private static let spelled = Dictionary(uniqueKeysWithValues: [
        "2D", "3D", "AO", "BVH", "CPU", "CRC-32", "DirectX", "FPS", "GLB", "glTF", "GPU", "ID", "JSON", "OBJ", "PC2", "PSNR", "SHA-256", "UI", "USD", "UV",
    ].map { ($0.lowercased().replacing("-", with: ""), $0) })

    /// "usedLearnedModel" becomes "Used learned model", and "aoRadius" becomes "AO radius".
    static func words(_ key: String) -> String {
        if let words = special[key] { return words }
        var parts: [String] = []
        var last: Character = "A"
        for c in key {
            if parts.isEmpty || c.isUppercase && !last.isUppercase { parts.append(String(c)) } else { parts[parts.count - 1].append(c) }
            last = c
        }
        let text = parts.map { part in spelled[part.lowercased()] ?? (part == part.uppercased() ? part : part.lowercased()) }.joined(separator: " ")
        // "glTF" keeps its small letter.
        return spelled.values.contains(where: text.hasPrefix) ? text : text.prefix(1).uppercased() + text.dropFirst()
    }
}
