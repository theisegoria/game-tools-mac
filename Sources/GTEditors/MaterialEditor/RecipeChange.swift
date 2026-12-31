import Foundation
import GTCore
import MaterialLabKit

/// Turns an edited recipe into the input of `material.derive`, and back. `apply` does exactly what the command does,
/// so the live preview shows what the command will make.
struct RecipeChange {
    /// The base colour in the file was already evened out, so a preset must not do it again.
    let evenedOut: Bool

    private struct Number {
        let name: String
        let value: @Sendable (MaterialRecipe) -> Float
        let set: @Sendable (inout MaterialRecipe, Float) -> Void
    }
    private static func number(_ name: String, _ path: WritableKeyPath<MaterialRecipe, Float> & Sendable) -> Number {
        Number(name: name, value: { $0[keyPath: path] }, set: { $0[keyPath: path] = $1 })
    }
    private static let numbers: [Number] = [
        number("heightStrength", \.heightStrength), number("normalStrength", \.normalStrength),
        number("roughness", \.roughnessBase), number("roughnessVariation", \.roughnessVariation),
        number("aoRadius", \.aoRadiusPixels), number("aoStrength", \.aoStrength),
        number("equalize", \.albedoEqualize), number("seamless", \.seamlessBlend),
        number("tileMetres", \.tileMetres), number("midRelief", \.midReliefShare),
        number("detailEvenness", \.detailEvenness), number("roughnessAlbedoLimit", \.roughnessAlbedoLimit),
        number("substrateRelief", \.substrateRelief),
    ]

    /// What has to be sent to get from one recipe to the other. Empty when they give the same material.
    func input(from saved: MaterialRecipe, to wanted: MaterialRecipe) -> [String: JSONValue] {
        var base = saved, input: [String: JSONValue] = [:]
        // The command can turn these off only by starting from the preset again.
        let startsAgain = wanted.preset != saved.preset || wanted.materialPreset != saved.materialPreset
            || (saved.assignedMetalnessEnabled && !wanted.assignedMetalnessEnabled)
            || (saved.nativeDetail != nil && wanted.nativeDetail == nil)
        if startsAgain {
            let name = wanted.materialPreset ?? Self.name(wanted.preset)
            input["preset"] = .string(name)
            base = start(name, from: saved)
        }
        func differs(_ a: Float, _ b: Float) -> Bool { abs(a - b) > 1e-4 }
        for n in Self.numbers where differs(n.value(base), n.value(wanted)) { input[n.name] = Self.json(n.value(wanted)) }
        if wanted.assignedMetalnessEnabled {
            if !base.assignedMetalnessEnabled || differs(base.assignedMetalness, wanted.assignedMetalness) {
                input["metalness"] = Self.json(wanted.assignedMetalness)
            }
        } else if base.assignedMetalnessEnabled {
            input["metalness"] = 0        // the preset itself is a metal
        }
        if let detail = wanted.nativeDetail, base.nativeDetail.map({ differs($0, detail) }) ?? true { input["nativeDetail"] = Self.json(detail) }
        if base.tileWrap != wanted.tileWrap { input["tile"] = .bool(wanted.tileWrap) }
        if base.bentNormalEnabled != wanted.bentNormalEnabled { input["bentNormal"] = .bool(wanted.bentNormalEnabled) }
        if base.normalYDown != wanted.normalYDown { input["directx"] = .bool(wanted.normalYDown) }
        if base.heightPolarity != wanted.heightPolarity { input["invertHeight"] = .bool(wanted.heightPolarity < 0) }
        if base.albedoRepair != wanted.albedoRepair { input["repair"] = .string(wanted.albedoRepair.rawValue) }
        if base.seamlessMode != wanted.seamlessMode { input["seamlessMode"] = .string(wanted.seamlessMode.rawValue) }
        return input
    }

    func apply(_ input: [String: JSONValue], to saved: MaterialRecipe) -> MaterialRecipe {
        var recipe = input["preset"]?.stringValue.map { start($0, from: saved) } ?? saved
        for n in Self.numbers { if let v = input[n.name]?.doubleValue { n.set(&recipe, Float(v)) } }
        if let v = input["metalness"]?.doubleValue { recipe.assignedMetalness = Float(v); recipe.assignedMetalnessEnabled = true }
        if let v = input["nativeDetail"]?.doubleValue { recipe.nativeDetail = Float(v) }
        if let v = input["tile"]?.boolValue { recipe.tileWrap = v }
        if let v = input["bentNormal"]?.boolValue { recipe.bentNormalEnabled = v }
        if let v = input["directx"]?.boolValue { recipe.normalYDown = v }
        if let v = input["invertHeight"]?.boolValue { recipe.heightPolarity = v ? -1 : 1 }
        if let v = input["repair"]?.stringValue.flatMap(AlbedoRepair.init(rawValue:)) { recipe.albedoRepair = v }
        if let v = input["seamlessMode"]?.stringValue.flatMap(SeamlessMode.init(rawValue:)) { recipe.seamlessMode = v }
        recipe.guideNormalWeight = 0      // the learned model is never used here
        return recipe
    }

    /// A preset's own settings, keeping what belongs to this material.
    func start(_ preset: String, from saved: MaterialRecipe) -> MaterialRecipe {
        var next = LibraryPreset.named(preset).map(MaterialRecipe.library)
            ?? MaterialEngine.defaultRecipe(for: MaterialPreset(externalName: preset) ?? .flat)
        if evenedOut { next.albedoEqualize = 0 }
        next.authoredAlbedo = saved.authoredAlbedo
        next.normalYDown = saved.normalYDown
        next.tileMetres = saved.tileMetres
        next.guideNormalWeight = 0
        return next
    }

    /// As in Material Lab's command line.
    static func name(_ preset: MaterialPreset) -> String {
        switch preset { case .coatedMetal: "coated-metal"; case .bareMetal: "bare-metal"; default: preset.rawValue }
    }

    /// Through text, so 0.45 stays 0.45 and never falls just outside a range.
    private static func json(_ value: Float) -> JSONValue { .number(Double("\(value)") ?? Double(value)) }
}
