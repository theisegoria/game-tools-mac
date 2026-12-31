import GTCore
import NeuralTextureKit
import SwiftUI

/// Open it on a material to train a texture from it, or on a texture to compare it with its material.
public struct TextureEditor: View {
    let session: TextureSession
    @State private var showsSettings = false
    public init(session: TextureSession) { self.session = session }

    public var body: some View {
        VStack(spacing: 0) {
            if let problem = session.problem {
                EditorNotice(.error, Text(verbatim: problem.message), detail: problem.next) { session.dismissProblem() }
            }
            if session.isTexture {
                switch session.stage {
                case .waiting(let job), .running(let job): RunStrip(session: session, job: job); Divider()
                default: EmptyView()
                }
                comparison
            } else {
                switch session.stage {
                case .none: page { TrainingSettingsCard(session: session) }
                case .waiting(let job): WaitingCard(session: session, job: job)
                case .running(let job): page { RunningCard(session: session, job: job) }
                case .failed(let job): ended(job, Text("Training failed"), "exclamationmark.triangle")
                case .canceled(let job): ended(job, Text("Training was stopped"), "stop.circle")
                case .done: if session.context.sources["texture"] == nil { finished } else { comparison }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func page(@ViewBuilder _ content: @escaping () -> some View) -> some View {
        GeometryReader { box in
            ScrollView { content().frame(maxWidth: 520).padding(EditorMetric.inset).frame(maxWidth: .infinity, minHeight: box.size.height) }
        }
    }

    /// It scrolls, because an error can be longer than a small window is high.
    private func ended(_ job: JobStatus, _ title: Text, _ symbol: String) -> some View {
        page { ending(job, title, symbol) }
    }
    private func ending(_ job: JobStatus, _ title: Text, _ symbol: String) -> some View {
        ContentUnavailableView {
            Label { title } icon: { Image(systemName: symbol) }
        } description: {
            if job.state == .failed, let error = job.error {
                Text(verbatim: [error.message, error.next].compactMap(\.self).joined(separator: "\n"))
            }
            Text("The run can't be resumed. Train again to start from the beginning.")
        } actions: {
            Button("Change Settings…") { session.startOver() }.buttonStyle(.borderedProminent)
        }
    }

    private var finished: some View {
        ContentUnavailableView {
            Label("The texture is ready", systemImage: "checkmark.circle")
        } description: {
            if let quality = session.shownQuality { Text("Average quality \(quality.mean.formatted(.number.precision(.fractionLength(1)))) dB. Higher is closer to the original.") }
        } actions: {
            if let id = session.trained { Button("Compare with the Original") { session.context.open(id) }.buttonStyle(.borderedProminent) }
            Button("Train Again…") { session.startOver() }
        }
    }

    // MARK: Compare

    @ViewBuilder private var comparison: some View {
        if let comparison = session.comparison {
            if comparison.original == nil {
                EditorNotice(.warning, Text("Only the texture is shown. The material it was trained from is missing or has other maps now."))
            } else if session.quality?.sameMaterial == false {
                EditorNotice(.warning, Text("The material changed after this was trained. The comparison is with the material as it is now."))
            }
            CompareCanvas(session: session)
                .padding(.horizontal, EditorMetric.inset).padding(.top, 60).padding(.bottom, EditorMetric.inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quinary)
                .overlay(alignment: .top) { controls(comparison).padding(EditorMetric.gap) }
            Divider()
            facts(comparison)
        } else if let reason = session.comparisonProblem {
            page {
                ContentUnavailableView {
                    Label("This texture can't be opened", systemImage: "exclamationmark.triangle")
                } description: { Text(verbatim: reason) } actions: { Button("Try Again") { session.compare() } }
            }
        } else {
            ProgressView("Decoding the texture…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func controls(_ comparison: TextureComparison) -> some View {
        @Bindable var session = session
        return HStack(spacing: 10) {
            Picker("Map", selection: $session.role) {
                ForEach(comparison.layout.roles) { Label($0.label, systemImage: $0.symbol).tag($0) }
            }
            .fixedSize()
            if comparison.original != nil {
                Divider().frame(height: 18)
                Picker("View", selection: $session.view) {
                    Text("Split").tag(TextureSession.View.split)
                    Text("Difference").tag(TextureSession.View.difference)
                }
                .pickerStyle(.segmented).fixedSize()
            }
        }
        .labelsHidden()
        .padding(.horizontal, 12).frame(height: 40)
        .glassEffect()
        .accessibilityElement(children: .contain).accessibilityLabel(Text("Comparison options"))
    }

    private func facts(_ comparison: TextureComparison) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 24) { figures(comparison); Spacer(minLength: 0); again }
            // The smallest window has no room for the button beside the figures.
            VStack(alignment: .leading, spacing: 8) { HStack(spacing: 16) { figures(comparison) }; again }
        }
        .padding(.horizontal, EditorMetric.inset).padding(.vertical, 8).frame(minHeight: 56)
    }

    @ViewBuilder private func figures(_ comparison: TextureComparison) -> some View {
        let facts = comparison.facts, quality = session.shownQuality
        if let value = quality?.channels[session.role] { Fact(title: Text("This map"), value: decibels(value)) }
        if let quality { Fact(title: Text("All maps"), value: decibels(quality.mean)) }
        Fact(title: Text("On disk"), value: facts.textureBytes.formatted(.byteCount(style: .file)))
        if let bytes = facts.sourceBytes { Fact(title: Text("Original maps"), value: bytes.formatted(.byteCount(style: .file))) }
        Fact(title: Text("Size"), value: "\(facts.size) × \(facts.size)")
    }

    @ViewBuilder private var again: some View {
        if session.material != nil {
            Button("Train Again…") { if session.isTexture { showsSettings = true } else { session.startOver() } }
                .fixedSize()
                .popover(isPresented: $showsSettings, arrowEdge: .top) {
                    TrainingSettingsCard(session: session) { showsSettings = false }.padding(EditorMetric.inset).frame(width: 420)
                }
        }
    }
    private func decibels(_ value: Double) -> String { String(localized: "\(value.formatted(.number.precision(.fractionLength(1)))) dB") }

    private struct Fact: View {
        let title: Text
        let value: String
        var body: some View {
            VStack(alignment: .leading, spacing: 1) {
                title.font(.caption).foregroundStyle(.secondary)
                Text(verbatim: value).font(.callout.weight(.medium)).monospacedDigit()
            }
            .lineLimit(1).fixedSize()
            .accessibilityElement(children: .combine)
        }
    }
}

/// The original on the left of the line, the texture on the right.
struct CompareCanvas: View {
    @Bindable var session: TextureSession
    @FocusState private var focused: Bool

    var body: some View {
        if let pictures = session.pictures, let decoded = pictures.decoded {
            if session.view == .difference, let difference = pictures.difference {
                MapPicture(image: difference)
                    .overlay(alignment: .bottom) { tag(Text("Difference, ten times stronger")).padding(10) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Difference between the original and the texture, \(session.role.label)"))
                    .accessibilityAddTraits(.isImage)
            } else if let original = pictures.original {
                MapPicture(image: decoded)
                    .overlay {
                        GeometryReader { box in
                            let x = box.size.width * session.split
                            MapPicture(image: original).mask(alignment: .leading) { Rectangle().frame(width: x) }
                            Rectangle().fill(.white).frame(width: 2).shadow(color: .black.opacity(0.5), radius: 2)
                                .position(x: x, y: box.size.height / 2)
                            Image(systemName: "arrow.left.and.right").font(.callout.weight(.semibold)).frame(width: 34, height: 34)
                                .glassEffect(.regular.interactive(), in: .circle)
                                .overlay { if focused { Circle().strokeBorder(.tint, lineWidth: 3).padding(-3) } }
                                .position(x: x, y: box.size.height / 2)
                            Color.clear.contentShape(.rect)
                                .gesture(DragGesture(minimumDistance: 0).onChanged { focused = true; move(to: $0.location.x / max(box.size.width, 1)) })
                        }
                    }
                    .overlay(alignment: .bottomLeading) { tag(Text("Original")).padding(10) }
                    .overlay(alignment: .bottomTrailing) { tag(Text("Texture")).padding(10) }
                    .focusable().focusEffectDisabled().focused($focused)
                    .onMoveCommand { direction in
                        if direction == .left { move(to: session.split - 0.05) } else if direction == .right { move(to: session.split + 0.05) }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Original and texture side by side, \(session.role.label)"))
                    .accessibilityValue(Text("\(session.split.formatted(.percent.precision(.fractionLength(0)))) original"))
                    .accessibilityAdjustableAction { move(to: session.split + ($0 == .increment ? 0.1 : -0.1)) }
            } else {
                MapPicture(image: decoded)
                    .accessibilityElement(children: .ignore).accessibilityLabel(Text("Texture, \(session.role.label)")).accessibilityAddTraits(.isImage)
            }
        } else {
            ProgressView().accessibilityLabel(Text("Making the pictures"))
        }
    }
    private func move(to value: Double) { session.split = min(max(value, 0), 1) }
    private func tag(_ text: Text) -> some View {
        text.font(.caption.weight(.medium)).foregroundStyle(.white).padding(.horizontal, 8).padding(.vertical, 3)
            .background(.black.opacity(0.55), in: .capsule).allowsHitTesting(false)
    }
}

extension ChannelRole {
    /// The library's own names are not translated.
    var label: String {
        switch self {
        case .albedo: String(localized: "Base colour")
        case .normal: String(localized: "Normal")
        case .roughness: String(localized: "Roughness")
        case .ambientOcclusion: String(localized: "Ambient occlusion")
        case .height: String(localized: "Height")
        case .metallic: String(localized: "Metalness")
        case .emissive: String(localized: "Emission")
        case .bentNormal: String(localized: "Bent normal")
        case .cavity: String(localized: "Cavity")
        case .opacity: String(localized: "Opacity")
        }
    }
}
