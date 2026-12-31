import GTCore
import MaterialLabKit
import SwiftUI

/// A material's preview with its maps below. The settings are a separate view, `MaterialRecipePanel`, for the window's
/// inspector: at 1280 × 800 with both side columns open the middle is 760 points wide, too little for a third column.
public struct MaterialEditor: View {
    let session: MaterialSession
    let showsRecipe: Bool

    /// `showsRecipe` puts the settings beside the preview, for a window without an inspector.
    public init(session: MaterialSession, showsRecipe: Bool = false) { self.session = session; self.showsRecipe = showsRecipe }

    public var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                notices
                stage.frame(maxWidth: .infinity, maxHeight: .infinity)
                if session.phase == .ready {
                    Divider()
                    MapStrip(material: session.preview, selection: Binding(get: { session.map }, set: { session.map = $0; session.mode = .flat }))
                        .padding(.horizontal, EditorMetric.gap).padding(.vertical, 8)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if showsRecipe {
                Divider()
                MaterialRecipePanel(session: session).frame(width: 280)
            }
        }
    }

    @ViewBuilder private var notices: some View {
        if let problem = session.problem {
            EditorNotice(.error, Text(verbatim: problem.message), detail: problem.next) { session.dismissProblem() }
        }
        if let text = session.previewProblem, session.phase == .ready {
            EditorNotice(.error, Text("The preview could not be made."), detail: text)
        }
        if session.file?.hasOwnMaps == true {
            EditorNotice(.warning, Text("Some maps were made by hand. Changing a setting replaces them with estimates, and so does this preview."))
        } else if session.file?.usedLearnedModel == true {
            EditorNotice(.info, Text("This material was made with the learned model. The preview and any change here do not use it."))
        }
    }

    @ViewBuilder private var stage: some View {
        switch session.phase {
        case .loading:
            ProgressView("Opening the material…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let reason):
            ContentUnavailableView {
                Label("This material can't be opened", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: reason)
            } actions: {
                Button("Try Again") { session.retry() }
            }
        case .ready:
            ZStack {
                Rectangle().fill(.quinary)
                if let material = session.preview { picture(material) } else if session.previewProblem == nil { ProgressView("Making the preview…") }
            }
            .overlay(alignment: .top) { MaterialPreviewControls(session: session).padding(EditorMetric.gap) }
            .overlay(alignment: .bottomTrailing) { status.padding(EditorMetric.gap) }
            .clipped()
        }
    }

    @ViewBuilder private func picture(_ material: DerivedMaterial) -> some View {
        switch session.mode {
        case .solid:
            MaterialPreview3D(material: material, shape: session.shape, lighting: .builtIn(session.lighting), surface: session.surface)
        case .flat:
            if let image = material.previews[session.map] {
                MapPicture(image: image, repeats: session.showsTiles ? 3 : 1)
                    .padding(.horizontal, EditorMetric.inset).padding(.top, 60).padding(.bottom, EditorMetric.inset)
                    .accessibilityElement()
                    .accessibilityLabel(session.showsTiles ? Text("\(session.map.title) map, repeated three by three") : Text("\(session.map.title) map"))
                    .accessibilityAddTraits(.isImage)
            } else {
                ContentUnavailableView("This map isn't made with these settings", systemImage: "square.dashed")
            }
        }
    }

    /// Quick previews would only flicker, so progress shows when it has something to say.
    @ViewBuilder private var status: some View {
        if session.isSaving {
            pill { ProgressView().controlSize(.small); Text("Saving the change…") }
        } else if let progress = session.progress, session.preview != nil {
            pill {
                ProgressView(value: progress).frame(width: 70).accessibilityLabel(Text("Updating the preview"))
                Text(progress, format: .percent.precision(.fractionLength(0))).monospacedDigit().frame(width: 36, alignment: .trailing)
            }
        }
    }
    private func pill(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 8, content: content).font(.callout).padding(.horizontal, 12).frame(height: 30).glassEffect()
            .accessibilityElement(children: .combine)
    }
}

/// Floats over the preview. It changes only what is shown, never the material.
struct MaterialPreviewControls: View {
    @Bindable var session: MaterialSession
    @State private var showsSurface = false

    var body: some View {
        // In the smallest window the two menus are narrower and shorten their titles.
        ViewThatFits(in: .horizontal) { row(menus: nil); row(menus: 112) }
            .accessibilityElement(children: .contain).accessibilityLabel(Text("Preview options"))
    }

    private func row(menus width: CGFloat?) -> some View {
        HStack(spacing: 10) {
            Picker("View", selection: $session.mode) {
                Text("3D").tag(MaterialSession.Mode.solid)
                Text("Map").tag(MaterialSession.Mode.flat)
            }
            .pickerStyle(.segmented).fixedSize()
            Divider().frame(height: 18)
            switch session.mode {
            case .solid:
                Picker("Shape", selection: $session.shape) {
                    ForEach(PreviewShape.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                .fixedSize(horizontal: width == nil, vertical: true).frame(width: width)
                Picker("Light", selection: $session.lighting) {
                    ForEach(PreviewEnvironment.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                .fixedSize(horizontal: width == nil, vertical: true).frame(width: width)
                Button { showsSurface.toggle() } label: {
                    Label("Wear and water", systemImage: "drop").labelStyle(.iconOnly).frame(width: 26, height: 24).contentShape(.rect)
                }
                    .buttonStyle(.borderless)
                    .foregroundStyle(session.surface.isNeutral ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                    .help("Try depth, water and wear in the preview")
                    .popover(isPresented: $showsSurface, arrowEdge: .bottom) { surface }
            case .flat:
                Text(session.map.title).font(.callout.weight(.medium)).accessibilityHidden(true)
                Toggle("Repeat 3 × 3", systemImage: "square.grid.3x3", isOn: $session.showsTiles)
                    .toggleStyle(.button).labelStyle(.iconOnly).help("Repeat the map to check its edges")
            }
        }
        .labelsHidden()
        .padding(.horizontal, 12).frame(height: 40)
        .glassEffect()
    }

    private var surface: some View {
        VStack(alignment: .leading, spacing: EditorMetric.gap) {
            ParameterRow(title: String(localized: "Depth"), value: $session.surface.displacement, range: PreviewSurface.displacementRange)
            ParameterRow(title: String(localized: "Water"), value: $session.surface.wetness, range: 0...1)
            ParameterRow(title: String(localized: "Wear"), value: $session.surface.wear, range: 0...1)
            HStack {
                Text("Only in the preview").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Reset") { session.surface = PreviewSurface() }.disabled(session.surface.isNeutral)
            }
        }
        .padding(EditorMetric.inset).frame(width: 260)
    }
}
