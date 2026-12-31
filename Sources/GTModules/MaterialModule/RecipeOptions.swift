import Foundation
import GTCore
import MaterialLabKit

/// The recipe settings a caller may change, with the ranges Material Lab itself uses.
enum RecipeOptions {
    struct Number: Sendable {
        let field: Field
        let set: @Sendable (inout MaterialRecipe, Float) -> Void
    }
    struct Switch: Sendable {
        let field: Field
        let set: @Sendable (inout MaterialRecipe, Bool) -> Void
    }
    typealias Range = MaterialRecipe.Range

    static let numbers: [Number] = [
        number("heightStrength", Range.heightStrength, "Depth of the relief") { $0.heightStrength = $1 },
        number("normalStrength", Range.normalStrength, "Strength of the normals") { $0.normalStrength = $1 },
        number("roughness", Range.roughness, "Base roughness, 0 glossy to 1 matte") { $0.roughnessBase = $1 },
        number("roughnessVariation", Range.roughness, "How much roughness varies") { $0.roughnessVariation = $1 },
        number("aoRadius", Range.aoRadius, "Occlusion radius, in pixels of a 1024 map") { $0.aoRadiusPixels = $1 },
        number("aoStrength", Range.aoStrength, "Strength of the occlusion") { $0.aoStrength = $1 },
        number("metalness", Range.metalness, "Metalness of the whole surface; also adds the packed ORM map") {
            $0.assignedMetalness = $1; $0.assignedMetalnessEnabled = true
        },
        number("equalize", Range.albedoEqualize, "Evens out lighting in the base colour") { $0.albedoEqualize = $1 },
        number("seamless", Range.seamlessBlend, "Width of the edge blend that makes it tile") { $0.seamlessBlend = $1 },
        number("tileMetres", Range.tileMetres, "Real width of the tile in metres; 0 is unknown") { $0.tileMetres = $1 },
        number("midRelief", Range.midReliefShare, "Least share of relief from seams, chips and dents") { $0.midReliefShare = $1 },
        number("detailEvenness", Range.detailEvenness, "Lifts fine relief in quiet areas") { $0.detailEvenness = $1 },
        number("roughnessAlbedoLimit", Range.unit, "How far roughness may follow brightness; 1 is no limit") { $0.roughnessAlbedoLimit = $1 },
        number("substrateRelief", Range.unit, "Fine unevenness of paint, flat preset only") { $0.substrateRelief = $1 },
        number("nativeDetail", Range.unit, "Fine roughness detail above 1024 pixels") { $0.nativeDetail = $1 },
    ]
    static let switches: [Switch] = [
        toggle("tile", "Treat the edges as repeating") { $0.tileWrap = $1 },
        toggle("bentNormal", "Also write a bent normal map") { $0.bentNormalEnabled = $1 },
        toggle("directx", "Write normals with green pointing down (DirectX)") { $0.normalYDown = $1 },
        toggle("invertHeight", "Dark areas are raised instead of bright ones") { $0.heightPolarity = $1 ? -1 : 1 },
    ]
    static let seamlessMode = Field("seamlessMode", .choice(SeamlessMode.allCases.map(\.rawValue)), "How the edges are joined: cut for bricks and planks, blend for sand and noise")
    static let repair = Field("repair", .choice(AlbedoRepair.allCases.map(\.rawValue)), "Rebuild the base colour so it tiles")
    static let preset = Field("preset", .choice(presetNames), "The kind of material; see material.presets")

    static let fields = [preset] + numbers.map(\.field) + [seamlessMode, repair] + switches.map(\.field)

    /// Material Lab's named presets, then its six basic surface types, spelled as in its CLI.
    static let presetNames = LibraryPreset.all.map(\.id) + MaterialPreset.allCases.map(basicName)

    static func basicName(_ preset: MaterialPreset) -> String {
        switch preset {
        case .coatedMetal: "coated-metal"
        case .bareMetal: "bare-metal"
        default: preset.rawValue
        }
    }

    static func recipe(preset name: String) throws -> MaterialRecipe {
        if let library = LibraryPreset.named(name) { return .library(library) }
        guard let basic = MaterialPreset(externalName: name) else {
            throw CommandError("usage.badChoice", "There is no preset \"\(name)\".", next: "Run: gametools material presets")
        }
        return MaterialEngine.defaultRecipe(for: basic)
    }

    /// Applies the given settings on top of `recipe`. The learned model is always off.
    static func apply(_ input: JSONValue, to recipe: inout MaterialRecipe) {
        for n in numbers { if let v = input[n.field.name]?.doubleValue { n.set(&recipe, Float(v)) } }
        for s in switches { if let v = input[s.field.name]?.boolValue { s.set(&recipe, v) } }
        if let mode = input[seamlessMode.name]?.stringValue.flatMap(SeamlessMode.init(rawValue:)) { recipe.seamlessMode = mode }
        if let mode = input[repair.name]?.stringValue.flatMap(AlbedoRepair.init(rawValue:)) { recipe.albedoRepair = mode }
        recipe.guideNormalWeight = 0
    }

    /// Only the recipe settings the caller gave.
    static func given(in input: JSONValue) -> [String: JSONValue] {
        Dictionary(uniqueKeysWithValues: fields.compactMap { f in input[f.name].map { (f.name, $0) } })
    }

    private static func number(_ name: String, _ range: ClosedRange<Float>, _ summary: String,
                               _ set: @escaping @Sendable (inout MaterialRecipe, Float) -> Void) -> Number {
        // Through text, so 0.45 stays 0.45 and not 0.44999998.
        let limits = Double("\(range.lowerBound)")!...Double("\(range.upperBound)")!
        return Number(field: Field(name, .number, summary, range: limits), set: set)
    }
    private static func toggle(_ name: String, _ summary: String, _ set: @escaping @Sendable (inout MaterialRecipe, Bool) -> Void) -> Switch {
        Switch(field: Field(name, .bool, summary), set: set)
    }
}
