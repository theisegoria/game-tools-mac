import Foundation
import GTCore
import VoxelOctreeBakerKit

/// Settings by name: `cell`, `solid`, `pose`, `edit.add`, `edit.remove`.
enum VoxelSettings {
    static let switches = ["fit", "solid", "shellParity", "metal", "partitioned"]
    static var names: [String] { Engine.controls.map(\.key) + ["solid", "shellParity", "metal", "partitioned", "pose", "edit.add", "edit.remove"] }

    /// Returns the value before the change. The tool's own rules are checked when the project is encoded and read again.
    static func apply(_ name: String, _ text: String, to project: inout Project) throws -> JSONValue {
        if switches.contains(name) {
            let on = try flag(text, name)
            switch name {
            case "fit":
                try needsMesh(project, name, unless: !on)
                let old = project["fit"]
                if (old > 0.5) != on { project["fit"] = on ? 1 : 0 }
                return .bool(old > 0.5)
            case "solid":
                try needsMesh(project, name, unless: !on)
                let old = project.solid == true
                if old != on { project.solid = on ? true : nil }
                return .bool(old)
            case "shellParity":
                try needsMesh(project, name, unless: !on)
                let old = project.shellParity == true
                if old != on { project.setShellParity(on) }
                return .bool(old)
            case "metal":
                try needsMesh(project, name, unless: !on)
                let old = project.metal == true
                if old != on { project.metal = on ? true : nil }
                return .bool(old)
            default:
                guard !on || !project.isOctree else { throw readOnly(name) }
                let old = project.partitioned == true
                if old != on { project.partitioned = on ? true : nil }
                return .bool(old)
            }
        }
        if let control = Engine.controls.first(where: { $0.key == name }) {
            if name == "scale" { try needsMesh(project, name) }
            guard name != "cell" || !project.isOctree else { throw readOnly(name) }
            let old = project[name], value = try number(text, name, control.range)
            if value != old { project[name] = value }
            return .number(old)
        }
        switch name {
        case "pose":
            let old: JSONValue = project.morphPose.map { .string("\($0.clip):\($0.seconds)") } ?? "none"
            if text == "none" {
                if project.morphPose != nil { project.setMorphPose(nil) }
                return old
            }
            guard ["gltf", "glb"].contains(Engine.recipeMeshExtension(project) ?? "") else {
                throw CommandError("usage.notUsed", "Only a glTF or GLB mesh has poses.", next: "Pass none, or choose another project.")
            }
            let parts = text.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, let clip = Int(parts[0]), clip >= 0, let seconds = Double(parts[1]), seconds >= 0, Float(seconds).isFinite else {
                throw CommandError("usage.wrongType", "\"\(text.prefix(80))\" is not a pose.", next: "Use <clip>:<seconds>, such as 0:0.5, or none.")
            }
            project.setMorphPose(MorphPose(clip: clip, seconds: seconds))
            return old
        case "edit.add":
            guard !project.isOctree else { throw readOnly(name) }
            guard !project.isTerrain || project.isVolume else {
                throw CommandError("usage.notUsed", "Height columns are dug, not edited.", next: "Dig in the editor.")
            }
            let edit = try edit(text), old = project.edits ?? []
            // As in the tool: an edit fills the mesh first.
            if !project.isVolume, project.solid != true { project.solid = true }
            project.edits = old + [edit]
            return .int(old.count)
        case "edit.remove":
            let old = project.edits ?? []
            guard let n = text == "last" ? old.count : Int(text), (1...max(1, old.count)).contains(n), !old.isEmpty else {
                throw CommandError("usage.noSuchEdit", "There is no edit \(text.prefix(80)).", next: old.isEmpty ? "This project has no edits." : "Use 1 to \(old.count), or last.")
            }
            var edits = old
            edits.remove(at: n - 1)
            project.edits = edits.isEmpty ? nil : edits
            return .int(old.count)
        default:
            throw CommandError("usage.unknownSetting", "There is no setting \"\(name.prefix(80))\".", next: "Use one of: \(names.joined(separator: ", ")).")
        }
    }

    /// The same text as the tool's `--edit`: operation,x,y,z,radius, then a material or a roughness. A capsule has its end before the radius.
    static func edit(_ text: String) throws -> VolumeEdit {
        func bad(_ why: String) -> CommandError {
            CommandError("usage.badEdit", "\"\(text.prefix(120))\" is not an edit: \(why)",
                         next: "Use operation,x,y,z,radius in meters, such as cut,0,1,0,0.5 or paint-box,0,1,0,0.5,slate.")
        }
        let fields = text.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard let first = fields.first, let operation = VolumeEdit.Operation(rawValue: first) else {
            throw bad("the operation must be one of \(VolumeEdit.Operation.allCases.filter { !$0.isBrick }.map(\.rawValue).joined(separator: ", ")).")
        }
        guard !operation.isBrick else { throw bad("a brick brush needs its own file. Add it in the editor.") }
        let count = operation.isCapsule ? 8 : 5
        guard fields.count == count || fields.count == count + 1 else { throw bad("it needs \(count - 1) numbers.") }
        let numbers = fields[1..<count].compactMap(Double.init)
        guard numbers.count == count - 1, numbers.allSatisfy(\.isFinite), numbers.last! > 0 else { throw bad("it needs numbers, and a radius above 0.") }
        let extra = fields.count > count ? fields[count] : nil
        var material: VolumeEdit.Material?, roughness: UInt8?
        if operation.isRoughness {
            roughness = extra.flatMap { UInt8($0) }
            guard roughness != nil else { throw bad("it needs a roughness from 0 to 255.") }
        } else if let extra {
            material = VolumeEdit.Material(rawValue: extra)
            guard material != nil, !operation.isCut else {
                throw bad(operation.isCut ? "a cut has no material." : "the material must be \(VolumeEdit.Material.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
        }
        return VolumeEdit(operation: operation, center: SIMD3(numbers[0], numbers[1], numbers[2]), radius: numbers[count - 2], material: material,
                          end: operation.isCapsule ? SIMD3(numbers[3], numbers[4], numbers[5]) : nil, roughness: roughness)
    }

    private static func readOnly(_ name: String) -> CommandError {
        CommandError("usage.notUsed", "This project holds a baked octree, so \(name) cannot change.", next: "Start from the original mesh.")
    }

    private static func needsMesh(_ project: Project, _ name: String, unless off: Bool = false) throws {
        guard !off else { return }
        if project.isOctree { throw readOnly(name) }
        if project.isTerrain { throw CommandError("usage.notUsed", "\(name) is for meshes. This project holds terrain.", next: "Change cell instead.") }
    }

    private static func number(_ text: String, _ name: String, _ range: ClosedRange<Double>) throws -> Double {
        guard let value = Double(text), value.isFinite else {
            throw CommandError("usage.wrongType", "\(name) needs a number, not \"\(text.prefix(80))\".", next: "Use \(range.lowerBound) to \(range.upperBound).")
        }
        guard range.contains(value) else {
            throw CommandError("usage.outOfRange", "\(name) must be \(range.lowerBound) to \(range.upperBound).", next: "Choose a value in that range.")
        }
        return value
    }

    private static func flag(_ text: String, _ name: String) throws -> Bool {
        guard let value = Bool(text) else { throw CommandError("usage.wrongType", "\(name) needs true or false, not \"\(text.prefix(80))\".") }
        return value
    }
}
