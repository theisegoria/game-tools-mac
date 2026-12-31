import Foundation
import GTCore
import NeuralClothKit

/// The fabric and training settings of the tool's inspector and of its `train` command, by name.
/// Whether a value is allowed is the tool's own decision: ClothProject.validate.
enum ClothSettings {
    typealias Path<T> = WritableKeyPath<ClothProject, T> & Sendable

    struct Setting: Sendable {
        let name: String
        let needs: String
        let read: @Sendable (ClothProject) -> JSONValue
        /// Returns false when the text is not a value of the right kind.
        let write: @Sendable (inout ClothProject, String) throws -> Bool
    }

    static let all: [Setting] = [
        Setting(name: "name", needs: "a name", read: { .string($0.name) }, write: { $0.name = $1; return !$1.isEmpty }),
        // Fabric
        float("arealDensity", \.material.arealDensity), float("stretchStiffness", \.material.stretchStiffness), float("poissonRatio", \.material.poissonRatio),
        float("bendingStiffness", \.material.bendingStiffness), float("collisionMargin", \.material.collisionMargin),
        float("collisionStiffness", \.material.collisionStiffness), float("dragCoefficient", \.material.dragCoefficient),
        Setting(name: "plasticHinges", needs: "two numbers such as 0.5,0.1 (yield angle, rate), or none", read: {
            guard let yield = $0.material.plasticYield, let rate = $0.material.plasticRate else { return .null }
            return .string("\(yield),\(rate)")
        }, write: { project, text in
            if text == none { (project.material.plasticYield, project.material.plasticRate) = (nil, nil); return true }
            let pair = text.split(separator: ",").compactMap { Float($0) }
            guard pair.count == 2, text.count(where: { $0 == "," }) == 1 else { return false }
            (project.material.plasticYield, project.material.plasticRate) = (pair[0], pair[1])
            return true
        }),
        // Network
        names("driverJoints", \.training.driverJoints, of: { $0.skeleton.names }), int("basisSize", \.training.basisSize),
        int("dynamicHidden", \.training.dynamicHidden), int("window", \.training.window),
        choice("rootFeatures", \.training.rootFeatures, [.local, .headingFree]), choice("basisInitialization", \.training.basisInitialization, [.random, .laplacian]),
        // Training
        int("staticSteps", \.training.staticSteps), int("dynamicSteps", \.training.dynamicSteps), int("batchSize", \.training.batchSize),
        float("learningRate", \.training.learningRate),
        Setting(name: "learningRateSchedule", needs: "constant or cosine", read: { .string(($0.training.learningRateSchedule?.kind ?? .constant).rawValue) }, write: {
            guard let kind = LearningRateSchedule.Kind(rawValue: $1) else { return false }
            $0.training.learningRateSchedule = .init(kind: kind)
            return true
        }),
        float("gradientClipNorm", \.training.gradientClipNorm), int("burnInFrames", \.training.burnInFrames),
        int("contactRefreshInterval", \.training.contactRefreshInterval), float("recurrentInputNoise", \.training.recurrentInputNoise),
        float("detailWeight", \.training.detailWeight),
        Setting(name: "dynamicLossNormalization", needs: "true or false", read: { .bool($0.training.dynamicLossNormalization ?? false) }, write: {
            guard let on = Bool($1) else { return false }
            $0.training.dynamicLossNormalization = on
            return true
        }),
        Setting(name: "materialRange", needs: "all three ranges, such as stretch=0.5:2,density=0.5:2,bending=0.25:4, or none", read: { project in
            guard let r = project.training.materialRange else { return .null }
            return .string(MaterialRange.names.enumerated().map { "\($1)=\(r.min[$0]):\(r.max[$0])" }.joined(separator: ","))
        }, write: { project, text in
            if text == none { project.training.materialRange = nil; return true }
            guard let bounds = try? MaterialRange.parse(text, range: true) else { return false }
            project.training.materialRange = MaterialRange(min: bounds.0, max: bounds.1)
            return true
        }),
        names("validationSequences", \.training.validationSequences, of: { $0.sequences.map(\.name) }),
        Setting(name: "seed", needs: "a whole number", read: { .string(String($0.training.seed)) }, write: {
            guard let v = UInt64($1) else { return false }
            $0.training.seed = v
            return true
        }),
    ]
    static let allNames = all.map(\.name).sorted()

    static func values(of project: ClothProject) -> [String: JSONValue] {
        Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0.read(project)) })
    }

    /// Returns the value before the change. A value that stays the same leaves the project alone.
    static func apply(_ name: String, _ text: String, to project: inout ClothProject) throws -> JSONValue {
        guard let setting = all.first(where: { $0.name == name }) else {
            throw CommandError("usage.unknownSetting", "There is no setting \"\(name)\".", next: "Use one of: \(allNames.joined(separator: ", ")).")
        }
        let before = setting.read(project)
        var next = project
        guard try setting.write(&next, text) else {
            throw CommandError("usage.wrongType", "\(name) cannot be \"\(text)\".", next: "It needs \(setting.needs).")
        }
        guard setting.read(next) != before else { return before }
        do { try next.validate() } catch {
            throw CommandError("usage.outOfRange", "\(name) cannot be \(text). \(ClothModule.text(error))", next: "Choose another value. Nothing was changed.")
        }
        project = next
        return before
    }

    /// 0.24, not 0.23999999463558197.
    static func number(_ v: Float) -> JSONValue { .number(Double("\(v)") ?? Double(v)) }

    // MARK: Kinds of settings

    private static let none = "none"

    private static func float(_ name: String, _ path: Path<Float>) -> Setting {
        Setting(name: name, needs: "a number", read: { number($0[keyPath: path]) }, write: {
            guard let v = Float($1), v.isFinite else { return false }
            $0[keyPath: path] = v
            return true
        })
    }
    private static func float(_ name: String, _ path: Path<Float?>) -> Setting {
        Setting(name: name, needs: "a number, or none", read: { $0[keyPath: path].map(number) ?? .null }, write: {
            let v = Float($1)
            guard $1 == none || v?.isFinite == true else { return false }
            $0[keyPath: path] = v
            return true
        })
    }
    private static func int(_ name: String, _ path: Path<Int>) -> Setting {
        Setting(name: name, needs: "a whole number", read: { .int($0[keyPath: path]) }, write: {
            guard let v = Int($1) else { return false }
            $0[keyPath: path] = v
            return true
        })
    }
    private static func int(_ name: String, _ path: Path<Int?>) -> Setting {
        Setting(name: name, needs: "a whole number, or none", read: { $0[keyPath: path].map(JSONValue.int) ?? .null }, write: {
            let v = Int($1)
            guard $1 == none || v != nil else { return false }
            $0[keyPath: path] = v
            return true
        })
    }
    /// The first choice is what the tool uses when nothing is set.
    private static func choice<T: RawRepresentable & Sendable>(_ name: String, _ path: Path<T?>, _ choices: [T]) -> Setting where T.RawValue == String {
        Setting(name: name, needs: choices.map(\.rawValue).joined(separator: " or "), read: { .string(($0[keyPath: path] ?? choices[0]).rawValue) }, write: {
            guard let v = T(rawValue: $1) else { return false }
            $0[keyPath: path] = v
            return true
        })
    }

    private static func list(_ text: String, of known: [String]) throws -> [String] {
        let parts = text == none ? [] : text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if let unknown = parts.first(where: { !known.contains($0) }) {
            throw CommandError("usage.badChoice", "There is no \"\(unknown)\" in this project.", next: "Use names from: \(known.joined(separator: ", ")).")
        }
        return parts
    }
    private static func names(_ name: String, _ path: Path<[String]>, of known: @escaping @Sendable (ClothProject) -> [String]) -> Setting {
        Setting(name: name, needs: "names with commas between them", read: { .array($0[keyPath: path].map(JSONValue.string)) }, write: {
            $0[keyPath: path] = try list($1, of: known($0))
            return true
        })
    }
    private static func names(_ name: String, _ path: Path<[String]?>, of known: @escaping @Sendable (ClothProject) -> [String]) -> Setting {
        Setting(name: name, needs: "names with commas between them, or none", read: { .array(($0[keyPath: path] ?? []).map(JSONValue.string)) }, write: {
            let new = try list($1, of: known($0))
            $0[keyPath: path] = new.isEmpty ? nil : new
            return true
        })
    }
}
