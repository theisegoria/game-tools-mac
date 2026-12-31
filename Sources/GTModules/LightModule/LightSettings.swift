import Foundation
import GTCore
import StudioKit

/// Settings by name: a control such as `exposure`, a layer's gain `lamp0`, or its name `lamp0.name`.
enum LightSettings {
    /// The tool's sliders only stop at whole numbers for these.
    static let whole: Set<String> = ["rays", "layers", "level", "epochs"]

    /// Returns the value before the change.
    static func apply(_ name: String, _ text: String, to project: inout Project) throws -> JSONValue {
        if let control = Engine.controls.first(where: { $0.key == name }) {
            let value = try number(text, name, control.range)
            guard !whole.contains(name) || value.rounded() == value else {
                throw CommandError("usage.wrongType", "\"\(name)\" must be a whole number. Got \(text.prefix(80)).")
            }
            if name == "layers", project.lights != nil, value != project[name] {
                throw CommandError("usage.notUsed", "This scene's own lights set the number of layers.", next: "Split or merge layers in the editor.")
            }
            let old = project[name]
            project[name] = value
            return .number(old)
        }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard let id = parts.first, id.hasPrefix("lamp"), let index = Int(id.dropFirst(4)), id == Project.layerID(index),
              parts.count == 1 || (parts.count == 2 && parts[1] == "name") else {
            throw CommandError("usage.unknownSetting", "There is no setting \"\(name)\".",
                               next: "Use \(Engine.controls.map(\.key).joined(separator: ", ")), lamp0, or lamp0.name.")
        }
        guard index >= 0, index < Int(project["layers"]) else {
            throw CommandError("usage.noSuchLayer", "There is no layer \"\(id)\".", next: "It has lamp0 to lamp\(Int(project["layers"]) - 1).")
        }
        if parts.count == 2 {
            let old = project.layerTitle(index)
            do { try project.renameLayer(index, to: text) } catch {
                throw CommandError("usage.badLayerName", "\"\(text.prefix(80))\" cannot be used: \(error.localizedDescription)", next: "Use a name that no other layer has.")
            }
            return .string(old)
        }
        let old = project.values[id] ?? project[index % 2 == 0 ? "warm" : "cool"]
        project[id] = try number(text, name, 0...3)
        return .number(old)
    }

    private static func number(_ text: String, _ name: String, _ range: ClosedRange<Double>) throws -> Double {
        guard let n = Double(text), n.isFinite else {
            throw CommandError("usage.wrongType", "\"\(name)\" must be a number. Got \"\(text.prefix(80))\".")
        }
        guard range.contains(n) else {
            let style = FloatingPointFormatStyle<Double>.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never)
            throw CommandError("usage.outOfRange", "\"\(name)\" must be \(range.lowerBound.formatted(style)) to \(range.upperBound.formatted(style)). Got \(text).")
        }
        return n
    }
}
