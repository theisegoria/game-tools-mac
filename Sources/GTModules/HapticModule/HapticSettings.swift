import Foundation
import GTCore
import HapticComposerKit

/// Settings by name: `gain`, `bench.force`, `rule.impact.pitch`, `material.wood.loss`.
enum HapticSettings {
    static var rules: [String: (WritableKeyPath<ContactRule, Double>, ClosedRange<Double>)] { [
        "gain": (\.gain, 0...2), "pitch": (\.pitch, 0.2...3), "damping": (\.damping, 0.2...3),
    ] }
    static var materials: [String: (WritableKeyPath<SurfacePreset, Double>, ClosedRange<Double>)] { [
        "stiffness": (\.stiffness, 0.01...1), "loss": (\.loss, 0...1), "density": (\.density, 1...30000), "grainMM": (\.grainMM, 0.1...100),
        "modulusGPa": (\.modulusGPa, 0.001...1000), "poisson": (\.poisson, 0...0.499), "restitution": (\.restitution, 0...1),
    ] }
    static var bench: [String: (WritableKeyPath<Workbench, Double>, ClosedRange<Double>)] { [
        "speed": (\.speed, 0...20), "force": (\.force, 0...1000), "width": (\.width, 0...1),
    ] }

    /// Returns the value before the change.
    static func apply(_ name: String, _ text: String, to project: inout Project) throws -> JSONValue {
        if let control = Engine.controls.first(where: { $0.key == name }) {
            let old = project[name]
            project[name] = try number(text, name, control.range, whole: control.step == 1)
            return .number(old)
        }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, let group = parts.first, let field = parts.last else { throw unknown(name) }
        // An id may itself hold a dot.
        let id = parts.dropFirst().dropLast().joined(separator: ".")
        switch group {
        case "bench" where parts.count == 2: return try setBench(field, text, name, &project)
        case "rule" where parts.count > 2:
            guard let i = project.bench.rules.firstIndex(where: { $0.id == id }) else {
                throw CommandError("usage.noSuchRule", "There is no rule \"\(id)\".", next: "It has: \(project.bench.rules.map(\.id).joined(separator: ", ")).")
            }
            if let (path, range) = rules[field] {
                let old = project.bench.rules[i][keyPath: path]
                project.bench.rules[i][keyPath: path] = try number(text, name, range)
                return .number(old)
            }
            let wanted = text == "any" ? nil : text
            switch field {
            case "material":
                if let wanted { try requireMaterial(wanted, in: project) }
                let old = project.bench.rules[i].material
                project.bench.rules[i].material = wanted
                return .string(old ?? "any")
            case "tag":
                guard wanted.map(ContactRule.isTag) ?? true else {
                    throw CommandError("usage.badTag", "A tag needs 1 to 64 characters without spaces around it.", next: "Use any to remove the tag.")
                }
                let old = project.bench.rules[i].tag
                project.bench.rules[i].tag = wanted
                return .string(old ?? "any")
            default: throw unknown(name, fields: Array(rules.keys) + ["material", "tag"])
            }
        case "material" where parts.count > 2:
            guard let i = project.bench.materials.firstIndex(where: { $0.id == id }) else { throw noMaterial(id, project) }
            guard let (path, range) = materials[field] else { throw unknown(name, fields: Array(materials.keys)) }
            let old = project.bench.materials[i][keyPath: path]
            project.bench.materials[i][keyPath: path] = try number(text, name, range)
            return .number(old)
        default: throw unknown(name)
        }
    }

    private static func setBench(_ field: String, _ text: String, _ name: String, _ project: inout Project) throws -> JSONValue {
        if let (path, range) = bench[field] {
            let old = project.bench[keyPath: path]
            project.bench[keyPath: path] = try number(text, name, range)
            return .number(old)
        }
        switch field {
        case "a", "b":
            guard project.bench.materials.contains(where: { $0.id == text }) else { throw noMaterial(text, project) }
            let path: WritableKeyPath<Workbench, String> = field == "a" ? \.a : \.b
            let old = project.bench[keyPath: path]
            project.bench[keyPath: path] = text
            return .string(old)
        case "kind":
            guard ["impact", "slide"].contains(text) else {
                throw CommandError("usage.badChoice", "\"\(name)\" cannot be \"\(text)\".", next: "Choose impact or slide.")
            }
            let old = project.bench.kind
            project.bench.kind = text
            return .string(old)
        case "single":
            guard let on = Bool(text) else { throw CommandError("usage.badChoice", "\"\(name)\" cannot be \"\(text)\".", next: "Choose true or false.") }
            let old = project.bench.singleEvent
            project.bench.singleEvent = on
            return .bool(old)
        default: throw unknown(name, fields: Array(bench.keys) + ["a", "b", "kind", "single"])
        }
    }

    private static func number(_ text: String, _ name: String, _ range: ClosedRange<Double>, whole: Bool = false) throws -> Double {
        guard let n = Double(text), n.isFinite else {
            throw CommandError("usage.wrongType", "\"\(name)\" must be a number. Got \"\(text.prefix(80))\".")
        }
        // The tool would round it without a word.
        guard !whole || n == n.rounded() else {
            throw CommandError("usage.wrongType", "\"\(name)\" must be a whole number. Got \"\(text.prefix(80))\".")
        }
        guard range.contains(n) else {
            throw CommandError("usage.outOfRange", "\"\(name)\" must be \(range.lowerBound.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never))) to \(range.upperBound.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never))). Got \(text).")
        }
        return n
    }

    /// The file's own materials and the tool's stock ones, plus any the contacts define.
    private static func requireMaterial(_ id: String, in project: Project) throws {
        let known = RuleMaterials(project, events: RuleMaterials.EventIndex(project.input))
        guard known.ids.contains(id) else {
            throw CommandError("usage.noSuchMaterial", "There is no material \"\(id)\".", next: "Use any, or one of: \(known.ids.joined(separator: ", ")).")
        }
    }

    private static func noMaterial(_ id: String, _ project: Project) -> CommandError {
        CommandError("usage.noSuchMaterial", "There is no material \"\(id)\".", next: "It has: \(project.bench.materials.map(\.id).joined(separator: ", ")).")
    }

    private static func unknown(_ name: String, fields: [String] = []) -> CommandError {
        let next = fields.isEmpty
            ? "Use \(Engine.controls.map(\.key).joined(separator: ", ")), bench.<field>, rule.<id>.<field> or material.<id>.<field>."
            : "The fields are: \(fields.sorted().joined(separator: ", "))."
        return CommandError("usage.unknownSetting", "There is no setting \"\(name)\".", next: next)
    }
}
