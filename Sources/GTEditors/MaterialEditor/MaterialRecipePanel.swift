import GTCore
import MaterialLabKit
import SwiftUI

/// The material's settings as a form of their own, 250 points wide or more.
public struct MaterialRecipePanel: View {
    let session: MaterialSession
    public init(session: MaterialSession) { self.session = session }
    public var body: some View {
        Form { MaterialRecipeSections(session: session) }.formStyle(.grouped)
            .accessibilityLabel(Text("Material settings"))
    }
}

/// The same settings without a form, to sit in the inspector's own form below the asset's details.
public struct MaterialRecipeSections: View {
    @Bindable var session: MaterialSession
    public init(session: MaterialSession) { self.session = session }

    private var recipe: Binding<MaterialRecipe> { Binding(get: { session.recipe }, set: { session.edit($0) }) }

    public var body: some View {
        if session.phase == .ready {
            Section {
                Picker("Preset", selection: Binding(get: { session.presetName }, set: { session.choose(preset: $0) })) {
                    ForEach(LibraryPreset.byCategory, id: \.category) { group in
                        Section(group.category) { ForEach(group.presets) { Text($0.title).tag($0.id) } }
                    }
                    Section("Basic") { ForEach(MaterialPreset.allCases) { Text($0.title).tag(RecipeChange.name($0)) } }
                }
                Text("Every change is one undo step. Evening out light and tiling change the base colour itself, so those sliders return to zero once saved.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ReliefSection(recipe: recipe, baseline: session.baseline, isExpanded: $session.advanced)
            SurfaceSettings(recipe: recipe, baseline: session.baseline, isExpanded: $session.advanced, large: (session.file?.size ?? 0) > 1024)
            LightingTilingSection(recipe: recipe, baseline: session.baseline, isExpanded: $session.advanced, showingTiles: tiles)
            ExportConventionSection(recipe: recipe)
        } else if session.phase == .loading {
            Section { ProgressView("Opening the material…").frame(maxWidth: .infinity) }
        } else {
            Section { Text("No settings, because the material can't be opened.").foregroundStyle(.secondary) }
        }
    }

    /// Repeating is a way of looking at a flat map, so it brings that view forward.
    private var tiles: Binding<Bool> {
        Binding(get: { session.showsTiles && session.mode == .flat }, set: { session.showsTiles = $0; if $0 { session.mode = .flat } })
    }
}

/// Material Lab's own Surface section also holds the learned model's sliders, which don't belong here.
/// The rows, names and ranges are the same.
private struct SurfaceSettings: View {
    @Binding var recipe: MaterialRecipe
    let baseline: MaterialRecipe
    @Binding var isExpanded: Bool
    let large: Bool

    private static var keys: [WritableKeyPath<MaterialRecipe, Float>] {
        [\.roughnessBase, \.roughnessVariation, \.roughnessAlbedoLimit, \.albedoEqualize, \.assignedMetalness, \.detailEvenness]
    }

    var body: some View {
        Section {
            ParameterRow(title: String(localized: "Roughness"), value: $recipe.roughnessBase, range: MaterialRecipe.Range.roughness,
                         baseline: baseline.roughnessBase, help: String(localized: "0 is glossy, 1 is matte."))
            AdvancedGroup(isExpanded: $isExpanded) {
                ParameterRow(title: String(localized: "Roughness variation"), value: $recipe.roughnessVariation, range: MaterialRecipe.Range.roughness,
                             baseline: baseline.roughnessVariation, help: String(localized: "How much roughness follows the relief."))
                ParameterRow(title: String(localized: "Follow colour"), value: $recipe.roughnessAlbedoLimit, range: MaterialRecipe.Range.unit,
                             baseline: baseline.roughnessAlbedoLimit, help: String(localized: "How far roughness may follow brightness. 1 is no limit."))
                ParameterRow(title: String(localized: "Detail Evenness"), value: $recipe.detailEvenness, range: MaterialRecipe.Range.detailEvenness,
                             baseline: baseline.detailEvenness, help: String(localized: "Lifts fine relief in quiet areas."))
                // It does nothing at 1024 pixels and below, and the file wouldn't keep it.
                if large { NativeDetailRow(recipe: $recipe, baseline: baseline) }
            }
            ParameterRow(title: String(localized: "Even Out Lighting"), value: $recipe.albedoEqualize, range: MaterialRecipe.Range.albedoEqualize,
                         baseline: baseline.albedoEqualize, help: String(localized: "Flattens broad shading in the base colour."))
            Toggle("Assign metalness", isOn: $recipe.assignedMetalnessEnabled)
            if recipe.assignedMetalnessEnabled {
                ParameterRow(title: String(localized: "Metalness"), value: $recipe.assignedMetalness, range: MaterialRecipe.Range.metalness,
                             baseline: baseline.assignedMetalness, help: String(localized: "Your choice. It is never guessed from the colour."))
            }
        } header: {
            SectionHeader(title: String(localized: "Surface"), symbol: "circle.lefthalf.filled",
                          modified: recipe.differs(from: baseline, in: Self.keys) || recipe.assignedMetalnessEnabled != baseline.assignedMetalnessEnabled
                              || recipe.nativeDetail != baseline.nativeDetail) {
                recipe.reset(Self.keys, to: baseline) {
                    $0.assignedMetalnessEnabled = baseline.assignedMetalnessEnabled
                    $0.nativeDetail = baseline.nativeDetail
                }
            }
        }
    }
}
