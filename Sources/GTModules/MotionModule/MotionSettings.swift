import Foundation
import GTCore
import NeuralMotionStudioKit

/// Settings by name: `speed`, `footPosition`, `cleanFeet`, `up`, `tag`, `clip.1.trim`.
enum MotionSettings {
    struct Switch: Sendable {
        let get: @Sendable (Project) -> Bool
        let set: @Sendable (inout Project, Bool) -> Void
        var needsRig = false
    }

    /// The tool lists the trajectory weight twice.
    static let controls = Engine.controls + Engine.weighting.filter { w in !Engine.controls.contains { $0.key == w.key } }

    /// The same switches as in the tool's editor.
    static let switches: [String: Switch] = [
        "mirror": Switch(get: { $0["mirror"] > 0.5 }, set: { $0["mirror"] = $1 ? 1 : 0 }),
        "cleanFeet": Switch(get: { $0.cleanFeet }, set: { $0.cleanFeet = $1 }),
        "steadyFeet": Switch(get: { $0.steadyFeet }, set: { $0.steadyFeet = $1 }),
        "guideStance": Switch(get: { $0.guideStance }, set: { $0.guideStance = $1 }),
        "lockFeet": Switch(get: { $0.lockControllerFeet }, set: { $0.lockControllerFeet = $1 }),
        "conditionedFit": Switch(get: { $0.conditionedFit }, set: { $0.conditionedFit = $1 }),
        "getups": Switch(get: { $0.demoGetups }, set: { $0.demoGetups = $1 }),
        "preservePlants": Switch(get: { $0.preservePlants }, set: { $0.preservePlants = $1 }, needsRig: true),
        "pinHands": Switch(get: { $0["retargetHands"] > 0.5 }, set: { $0["retargetHands"] = $1 ? 1 : 0 }, needsRig: true),
    ]

    /// Returns the value before the change.
    static func apply(_ name: String, _ text: String, to project: inout Project, clips: [MotionFile.Clip]) throws -> JSONValue {
        if let control = controls.first(where: { $0.key == name }) {
            let old = project.values[name] ?? control.initial
            let value = try number(text, name, control.range, whole: name == "interval" || name == "learned")
            // The tool leaves out weights that were never touched, so don't write one that stays the same.
            if value != old { project[name] = value }
            return .number(old)
        }
        if let item = switches[name] {
            guard let value = Bool(text) else { throw CommandError("usage.wrongType", "\(name) needs true or false, not \"\(text)\".") }
            if item.needsRig, project.targetName == nil {
                throw CommandError("usage.notUsed", "\(name) needs a target rig, and this project has none.", next: "Pass --rig to motion.create, or load one in the editor.")
            }
            if name == "getups", value, project.input != nil {
                throw CommandError("usage.notUsed", "The four get-ups only fit the generated motion.", next: "Tag get-up ranges in your own clips as getup, in the editor.")
            }
            let old = item.get(project)
            if value != old { item.set(&project, value) }
            return .bool(old)
        }
        switch name {
        case "up":
            guard ["y", "z"].contains(text) else { throw CommandError("usage.badChoice", "\"\(text)\" is not an up axis.", next: "Use y or z.") }
            let old = project["up"] > 0.5 ? "z" : "y"
            if old != text { project["up"] = text == "z" ? 1 : 0 }
            return .string(old)
        case "tag":
            let old = project.matchTag
            if text == "all" { project.matchTag = nil } else {
                guard project.motionTags.contains(text) else {
                    throw CommandError("usage.badChoice", "There is no tag \"\(text)\".", next: "Use one of: \((["all"] + project.motionTags).joined(separator: ", ")).")
                }
                project.matchTag = text
            }
            return .string(old ?? "all")
        default: break
        }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0] == "clip", parts[2] == "trim" else { throw unknown(name) }
        guard let n = Int(parts[1]), clips.indices.contains(n - 1) else {
            throw CommandError("usage.noSuchClip", "There is no clip \(parts[1]).", next: "Use 1 to \(clips.count).")
        }
        let id = clips[n - 1].id
        do {
            let span = try Engine.stage(project.withoutHistory, page: 1, mode: 0, time: 0, session: MotionCache()).clips.first { $0.id == id }
            let edit: ClipEdit
            if text == "all" { edit = .restore(id) } else {
                let ends = text.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
                guard ends.count == 2, let first = ends[0], let last = ends[1] else {
                    throw CommandError("usage.wrongType", "\(name) needs two frames, not \"\(text)\".", next: "Pass such as 10-90, counted from 0 at 60 frames a second, or all.")
                }
                edit = .trim(id, first: first, last: last)
            }
            project = try project.editingClips(edit)
            return span.map { .string("\($0.first)-\($0.first + $0.count - 1)") } ?? .null
        } catch let error as CommandError { throw error } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("usage.outOfRange", "\(name) cannot be \(text): \(error.localizedDescription)", next: "Pass such as 10-90, or all.")
        }
    }

    private static func number(_ text: String, _ name: String, _ range: ClosedRange<Double>, whole: Bool) throws -> Double {
        guard let value = Double(text), value.isFinite, !whole || value == value.rounded() else {
            throw CommandError("usage.wrongType", "\(name) needs a \(whole ? "whole " : "")number, not \"\(text)\".", next: "Use \(range.lowerBound) to \(range.upperBound).")
        }
        guard range.contains(value) else {
            throw CommandError("usage.outOfRange", "\(name) must be \(range.lowerBound) to \(range.upperBound).", next: "Choose a value in that range.")
        }
        return value
    }

    private static func unknown(_ name: String) -> CommandError {
        let choices = controls.map(\.key) + switches.keys.sorted() + ["up", "tag", "clip.<number>.trim"]
        return CommandError("usage.unknownSetting", "There is no setting \"\(name)\".", next: "Use one of: \(choices.joined(separator: ", ")).")
    }
}
