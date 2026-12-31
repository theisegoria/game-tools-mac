import Foundation
import GTCore
import TerrainStudioKit

/// Settings by name: `rain`, `size`, `landform`, `stroke.1.strength`, `scatter.ground-cover.density`.
enum TerrainSettings {
    static let controls = Engine.controls + Engine.layerControls
    static let sizes = (6...11).map { String((1 << $0) + 1) }

    static var scatter: [String: (WritableKeyPath<ScatterLayer, Double>, ClosedRange<Double>)] { [
        "density": (\.densityPerHectare, 0...10_000), "clustering": (\.clustering, 0...1), "minHeight": (\.minHeightM, 0...655.35),
        "maxHeight": (\.maxHeightM, 0...655.35), "maxSlope": (\.maxSlopeDegrees, 0...90), "setback": (\.riverSetbackM, 0...32),
    ] }

    /// Returns the value before the change.
    static func apply(_ name: String, _ text: String, to project: inout Project) throws -> JSONValue {
        if name == "size" {
            guard let i = sizes.firstIndex(of: text) else {
                throw CommandError("usage.badChoice", "\"\(text)\" is not a size.", next: "Use one of: \(sizes.joined(separator: ", ")).")
            }
            let old = project.samplesPerSide
            if old != Int(text) { project["power"] = Double(6 + i) }
            return .int(old)
        }
        if name == "landform" {
            guard let shape = Landform(rawValue: text) else {
                throw CommandError("usage.badChoice", "\"\(text)\" is not a landform.", next: "Use one of: \(Landform.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            guard project.input == nil else {
                throw CommandError("usage.notUsed", "This landscape uses imported heights, so it has no landform.", next: "Make a new one with terrain.create --landform.")
            }
            let old = project.sourceLandform
            project.sourceLandform = shape
            return .string(old.rawValue)
        }
        if let control = controls.first(where: { $0.key == name }) {
            let old = project[name]
            // Relief moves in whole metres in the editor, but the tool accepts any value.
            let value = try number(text, name, control.range, whole: control.step == 1 && name != "relief")
            // The tool leaves out layer controls that were never touched, so don't write one that stays the same.
            if value != old { project[name] = value }
            return .number(old)
        }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { throw unknown(name) }
        let (group, id, field) = (parts[0], parts[1], parts[2])
        switch group {
        case "stroke":
            let count = project.brushes?.count ?? 0
            guard let n = Int(id), (1...max(1, count)).contains(n), count > 0 else {
                throw CommandError("usage.noSuchStroke", "There is no stroke \(id).", next: count == 0 ? "This landscape has no strokes." : "Use 1 to \(count).")
            }
            func set<T: Equatable>(_ path: WritableKeyPath<BrushLayer, T>, _ value: T) -> T {
                let old = project.brushes![n - 1][keyPath: path]
                project.brushes![n - 1][keyPath: path] = value
                return old
            }
            switch field {
            case "radius": return .number(set(\.radius, try number(text, name, 0.01...0.2)))
            case "strength": return .number(set(\.strength, try number(text, name, 0.05...1)))
            case "enabled": return .bool(set(\.enabled, try flag(text, name)))
            default: throw unknown(name, fields: ["radius", "strength", "enabled"])
            }
        case "scatter":
            guard let i = project.scatterLayers?.firstIndex(where: { $0.id == id }) else {
                let ids = (project.scatterLayers ?? []).map(\.id)
                throw CommandError("usage.noSuchLayer", "There is no scatter layer \"\(id)\".", next: ids.isEmpty ? "This landscape has none." : "It has: \(ids.joined(separator: ", ")).")
            }
            if let (path, range) = scatter[field] {
                let old = project.scatterLayers![i][keyPath: path]
                project.scatterLayers![i][keyPath: path] = try number(text, name, range)
                return .number(old)
            }
            switch field {
            case "seed":
                let old = project.scatterLayers![i].seed
                project.scatterLayers![i].seed = UInt32(try number(text, name, 0...Double(UInt32.max), whole: true))
                return .int(Int(old))
            case "enabled":
                let old = project.scatterLayers![i].enabled
                project.scatterLayers![i].enabled = try flag(text, name)
                return .bool(old)
            default: throw unknown(name, fields: Array(scatter.keys) + ["seed", "enabled"])
            }
        default: throw unknown(name)
        }
    }

    private static func number(_ text: String, _ name: String, _ range: ClosedRange<Double>, whole: Bool = false) throws -> Double {
        guard let value = Double(text), value.isFinite, !whole || value == value.rounded() else {
            throw CommandError("usage.wrongType", "\(name) needs a \(whole ? "whole " : "")number, not \"\(text)\".", next: "Use \(range.lowerBound) to \(range.upperBound).")
        }
        guard range.contains(value) else {
            throw CommandError("usage.outOfRange", "\(name) must be \(range.lowerBound) to \(range.upperBound).", next: "Choose a value in that range.")
        }
        return value
    }

    private static func flag(_ text: String, _ name: String) throws -> Bool {
        guard let value = Bool(text) else { throw CommandError("usage.wrongType", "\(name) needs true or false, not \"\(text)\".") }
        return value
    }

    private static func unknown(_ name: String, fields: [String]? = nil) -> CommandError {
        let choices = fields?.sorted() ?? controls.map(\.key) + ["size", "landform", "stroke.<number>.<field>", "scatter.<layer>.<field>"]
        return CommandError("usage.unknownSetting", "There is no setting \"\(name)\".", next: "Use one of: \(choices.joined(separator: ", ")).")
    }
}
