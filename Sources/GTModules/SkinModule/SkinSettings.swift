import Foundation
import GTCore
import StudioKit

/// Settings by name: the tool's own controls, then the ones its editor keeps in its panels.
/// Settings that only change what the editor shows are left out.
enum SkinSettings {
    static let axes = ["x", "y", "z"]
    static let regions = ["both", "stationary", "moving"]
    private static let whole: Set<String> = ["iterations", "joint"]
    /// The ranges of the editor's sliders.
    private static let panels: [String: ClosedRange<Double>] = [
        "gradient": 0...2, "minAngle": 0...135, "maxAngle": 0...135, "stationaryGain": 0.25...4, "hingeGain": 0.25...4, "movingGain": 0.25...4,
        "probeX": -100...100, "probeY": -100...100, "probeZ": -100...100, "probeRadius": 0.1...25,
    ]
    private static let switches: Set<String> = [
        "selfContact", "guardedTraining", "energy", "dynamics", "dents", "dentDetail", "elasticDents", "posedDents", "guardFolds", "probe",
    ]
    private static let initial = SkinTraining.initial.merging(["probeX": -11.5, "probeY": 8.4, "probeZ": 0, "probeRadius": 4]) { a, _ in a }
    static let names = (Engine.controls.map(\.key) + panels.keys + switches + ["dentRegion"]).sorted()

    private static func number(_ name: String, in project: Project) -> Double {
        project.values[name] ?? Engine.controls.first { $0.key == name }?.initial ?? initial[name] ?? 0
    }

    static func value(_ name: String, in project: Project) -> JSONValue {
        let value = number(name, in: project)
        if switches.contains(name) { return .bool(value > 0.5) }
        if name == "axis" { return .string(axes[Int(value)]) }
        if name == "dentRegion" { return .string(regions[min(2, max(0, Int(value)))]) }
        return .number(value)
    }

    /// Returns the value before the change.
    static func apply(_ name: String, _ text: String, to project: inout Project) throws -> JSONValue {
        guard names.contains(name) else {
            throw CommandError("usage.unknownSetting", "There is no setting \"\(name)\".", next: "Use one of: \(names.joined(separator: ", ")).")
        }
        let before = value(name, in: project), new: Double
        if switches.contains(name) {
            guard let on = Bool(text) else { throw CommandError("usage.wrongType", "\(name) needs true or false, not \"\(text)\".") }
            if on { try allow(name, in: project) }
            new = on ? 1 : 0
        } else if let choices = ["axis": axes, "dentRegion": regions][name] {
            guard let i = choices.firstIndex(of: text.lowercased()) else {
                throw CommandError("usage.badChoice", "\"\(text)\" is not a value for \(name).", next: "Use one of: \(choices.joined(separator: ", ")).")
            }
            new = Double(i)
        } else {
            let range = Engine.controls.first { $0.key == name }?.range ?? panels[name]!, whole = whole.contains(name)
            guard let v = Double(text), v.isFinite, !whole || v == v.rounded() else {
                throw CommandError("usage.wrongType", "\(name) needs a \(whole ? "whole " : "")number, not \"\(text)\".", next: "Use \(range.lowerBound) to \(range.upperBound).")
            }
            guard range.contains(v) else {
                throw CommandError("usage.outOfRange", "\(name) must be \(range.lowerBound) to \(range.upperBound).", next: "Choose a value in that range.")
            }
            new = v
        }
        // The tool leaves out settings that were never touched, so don't write one that stays the same.
        guard new != number(name, in: project) else { return before }
        project[name] = new
        if name == "joint" || name == "axis" {
            guard let mesh = project.input else {
                throw CommandError("usage.notUsed", "The sample arm has one fixed joint and axis.", next: "Use a character: skin.create --mesh <file>.")
            }
            // The tool's own import check, for the mesh that is already there.
            do { _ = try Engine.importCharacter(mesh, from: URL(filePath: project.inputName ?? "mesh.glb"), replacing: project) } catch {
                throw CommandError("usage.badJoint", "This character cannot bend there: \(error.localizedDescription)", next: "Choose another joint or axis.")
            }
        }
        return before
    }

    /// The editor grays these switches out in the same cases.
    private static func allow(_ name: String, in project: Project) throws {
        let needs = ["posedDents": "guardedTraining", "guardFolds": "posedDents"], excludes = ["selfContact": "guardedTraining", "guardedTraining": "selfContact"]
        if let other = needs[name], project[other] < 0.5 {
            throw CommandError("usage.notUsed", "\(name) only works with \(other).", next: "Set \(other) to true first.")
        }
        if let other = excludes[name], project[other] > 0.5 {
            throw CommandError("usage.notUsed", "\(name) and \(other) cannot be used together.", next: "Set \(other) to false first.")
        }
    }
}
