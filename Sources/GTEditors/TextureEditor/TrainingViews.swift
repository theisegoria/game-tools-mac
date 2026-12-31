import Charts
import GTCore
import NeuralTextureKit
import SwiftUI

/// What to train, how well, and how big the file will be.
struct TrainingSettingsCard: View {
    @Bindable var session: TextureSession
    var asked: () -> Void = {}
    @State private var otherTraining: String?

    var body: some View {
        VStack(alignment: .leading, spacing: EditorMetric.inset) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Train a neural texture").font(.title2.weight(.semibold))
                source.font(.callout).foregroundStyle(.secondary)
            }
            ForEach(session.scan?.problems ?? [], id: \.self) { problem in
                Label { Text(verbatim: problem) } icon: { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }.font(.callout)
            }
            if let problem = session.scanProblem {
                HStack {
                    Label { Text(verbatim: problem.message) } icon: { Image(systemName: "exclamationmark.octagon").foregroundStyle(.red) }.font(.callout)
                    Button("Try Again") { session.retryScan() }
                }
            }
            VStack(spacing: 6) {
                ForEach(QualityPreset.allCases) { PresetRow(preset: $0, bytes: session.estimate($0), selection: $session.settings.preset) }
            }
            .accessibilityElement(children: .contain).accessibilityLabel(Text("Quality"))
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: EditorMetric.gap, verticalSpacing: 10) {
                GridRow {
                    Text("Training")
                    Picker("Training", selection: $session.settings.length) {
                        Text("Quick look").tag(TrainingLength.preview)
                        Text("Standard").tag(TrainingLength.standard)
                        Text("Thorough").tag(TrainingLength.thorough)
                    }
                    .pickerStyle(.segmented)
                }
                if !session.smallerSizes.isEmpty {
                    GridRow {
                        Text("Size")
                        Picker("Size", selection: $session.settings.maxSize) {
                            Text("Same as the material").tag(Int?.none)
                            ForEach(session.smallerSizes, id: \.self) { Text(verbatim: "\($0) × \($0)").tag(Int?.some($0)) }
                        }
                        .fixedSize()
                    }
                }
                GridRow {
                    Text("Name")
                    TextField("Name", text: $session.settings.name)
                }
            }
            .labelsHidden()
            HStack(alignment: .center, spacing: EditorMetric.gap) {
                Text("You can stop a run, but not resume it. Stopping loses it.").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { Task { await session.train(); if session.problem == nil { asked() } } } label: { Text("Train").frame(minWidth: 72) }
                    .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction).disabled(!session.canTrain)
            }
            if let otherTraining {
                Label { Text(verbatim: otherTraining) } icon: { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }.font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // The editor's own notice is hidden behind this when it is a popover.
            if session.isTexture, let problem = session.problem {
                Label { Text(verbatim: problem.message) } icon: { Image(systemName: "exclamationmark.octagon").foregroundStyle(.red) }.font(.callout)
            }
        }
        .task {
            while !Task.isCancelled {
                otherTraining = await session.context.trainingWarning()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private var source: Text {
        guard let scan = session.scan else { return session.scanProblem == nil ? Text("Looking at the maps…") : Text("The maps could not be read.") }
        guard scan.trainable else { return Text("This material can't be trained yet.") }
        // As text, so a size in pixels gets no thousands separator, here as everywhere else.
        return Text("One small file replaces the \(scan.roles.count) maps of this material, at \(String(scan.size)) × \(String(scan.size)).")
    }
}

private struct PresetRow: View {
    let preset: QualityPreset
    let bytes: Int?
    @Binding var selection: QualityPreset
    var body: some View {
        let chosen = selection == preset
        Button { selection = preset } label: {
            HStack(spacing: 10) {
                Image(systemName: chosen ? "checkmark.circle.fill" : "circle").foregroundStyle(chosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                VStack(alignment: .leading, spacing: 1) {
                    title.fontWeight(.medium)
                    detail.font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let bytes { Text("About \(bytes.formatted(.byteCount(style: .file)))").font(.callout).monospacedDigit().foregroundStyle(.secondary).fixedSize() }
            }
            .padding(.horizontal, EditorMetric.gap).padding(.vertical, 5).frame(minHeight: 44)
            .background(chosen ? AnyShapeStyle(.tint.opacity(0.1)) : AnyShapeStyle(.quinary), in: .rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(chosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 1) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
    }
    private var title: Text {
        switch preset { case .qualityPlus: Text("Best quality"); case .quality: Text("Quality"); case .balanced: Text("Balanced"); case .compact: Text("Compact") }
    }
    private var detail: Text {
        switch preset {
        case .qualityPlus: Text("Closest to the original, slowest in a game")
        case .quality: Text("Close to the original")
        case .balanced: Text("Smaller, with some loss in fine detail")
        case .compact: Text("Smallest, for things seen from afar")
        }
    }
}

struct WaitingCard: View {
    let session: TextureSession
    let job: JobStatus
    var body: some View {
        ContentUnavailableView {
            Label { title } icon: { Image(systemName: job.state == .waitingForApproval ? "hand.raised" : "clock") }
        } description: {
            switch job.state {
            case .waitingForApproval: Text("Approve it in Jobs, below.")
            case .paused: EmptyView()
            default: Text("One training runs at a time on this Mac. This one starts by itself.")
            }
        } actions: {
            Button("Cancel") { Task { await session.stop(job) } }
        }
    }
    private var title: Text {
        switch job.state {
        case .waitingForApproval: Text("\(job.request.resultName) waits for your approval")
        case .paused: Text("\(job.request.resultName) is paused")
        default: Text("\(job.request.resultName) is next")
        }
    }
}

struct RunningCard: View {
    let session: TextureSession
    let job: JobStatus
    var body: some View {
        VStack(alignment: .leading, spacing: EditorMetric.inset) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Training \(job.request.resultName)").font(.title2.weight(.semibold))
                    RunText(job: job).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                StopButton(session: session, job: job)
            }
            HStack(spacing: EditorMetric.gap) {
                ProgressView(value: job.progress).accessibilityLabel(Text("Training"))
                Text(job.progress, format: .percent.precision(.fractionLength(0))).font(.callout).monospacedDigit().accessibilityHidden(true)
            }
            LossChart(losses: session.losses)
            Text("It keeps going if you close this window. A stopped run can't be resumed.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The same run in one line, above a texture that is already there.
struct RunStrip: View {
    let session: TextureSession
    let job: JobStatus
    var body: some View {
        // The step says as much as the bar, so the bar goes first where the room is small.
        ViewThatFits(in: .horizontal) { row(bar: true); row(bar: false) }
            .padding(.horizontal, EditorMetric.inset).padding(.vertical, 4).frame(minHeight: 40)
    }

    private func row(bar: Bool) -> some View {
        HStack(spacing: EditorMetric.gap) {
            Text("Training \(job.request.resultName)").font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle).help(job.request.resultName)
            if job.state == .running || job.state == .stopping {
                if bar { ProgressView(value: job.progress).frame(minWidth: 50, idealWidth: 50, maxWidth: 140).accessibilityLabel(Text("Training")) }
                RunText(job: job).font(.callout).foregroundStyle(.secondary).lineLimit(2).layoutPriority(1)
            } else if job.state == .waitingForApproval {
                Text("Waits for your approval").font(.callout).foregroundStyle(.secondary)
            } else if job.state == .paused {
                Text("Paused").font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Waiting for its turn").font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            StopButton(session: session, job: job).controlSize(.small).fixedSize()
        }
    }
}

private struct RunText: View {
    let job: JobStatus
    var body: some View {
        if job.state == .stopping {
            Text("Stopping…")
        } else if let step = job.metrics["step"]?.intValue, let steps = job.metrics["steps"]?.intValue {
            if let left = job.metrics["secondsLeft"]?.doubleValue, left >= 1 {
                Text("Step \(step) of \(steps), about \(Duration.seconds(left).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide, maximumUnitCount: 1))) left").monospacedDigit()
            } else {
                Text("Step \(step) of \(steps)").monospacedDigit()
            }
        } else if job.message.isEmpty {
            Text("Starting…")
        } else {
            Text(verbatim: Bundle.main.localizedString(forKey: job.message, value: job.message, table: nil))
        }
    }
}

private struct StopButton: View {
    let session: TextureSession
    let job: JobStatus
    @State private var asks = false
    var body: some View {
        Button("Stop…") { asks = true }
            .disabled(job.state == .stopping)
            .confirmationDialog("Stop training \(job.request.resultName)?", isPresented: $asks) {
                Button("Stop Training", role: .destructive) { Task { await session.stop(job) } }
                Button("Keep Training", role: .cancel) {}
            } message: { Text("The run is lost and can't be resumed.") }
    }
}

/// Lower is better. Errors shrink by powers of ten, so the scale does too.
struct LossChart: View {
    let losses: [TextureSession.Loss]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Error").font(.callout.weight(.medium))
                Spacer()
                if let last = losses.last { Text(last.value, format: .number.precision(.significantDigits(3))).font(.callout).monospacedDigit().foregroundStyle(.secondary) }
            }
            Group {
                if losses.count > 1 {
                    Chart(losses) { LineMark(x: .value("Step", $0.step), y: .value("Error", max($0.value, 1e-9))).foregroundStyle(.tint) }
                        .chartYScale(domain: .automatic(includesZero: false), type: .log)
                        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
                        .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) }
                } else {
                    Text("The first numbers appear in a moment").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 150)
        }
        .padding(EditorMetric.gap)
        .background(.quinary, in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Training error, lower is better"))
    }
}
