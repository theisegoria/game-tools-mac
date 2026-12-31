import GTCore
import SwiftUI

/// Always one line at the bottom. It opens into jobs, the log or agent activity.
struct ActivityBar: View {
    @Bindable var model: ShellModel
    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 4) {
                ForEach(ShellModel.Drawer.allCases) { item in
                    Button { model.drawer = model.drawer == item ? nil : item } label: {
                        HStack(spacing: 5) {
                            title(item).lineLimit(1).fixedSize()
                            if item == .jobs, !model.waiting.isEmpty {
                                Text(model.waiting.count, format: .number).font(.caption2.weight(.bold)).foregroundStyle(.white)
                                    .padding(.horizontal, 5).background(Color.attentionFill, in: .capsule)
                                    .accessibilityLabel(Text("\(model.waiting.count) waiting for approval"))
                            }
                        }
                        .font(.callout.weight(model.drawer == item ? .semibold : .regular))
                        .foregroundStyle(model.drawer == item ? .primary : .secondary)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(model.drawer == item ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .capsule)
                        .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(model.drawer == item ? .isSelected : [])
                }
                Spacer(minLength: 8)
                if let job = model.running.first {
                    // The name gives way first.
                    ViewThatFits(in: .horizontal) { running(job, named: true); running(job, named: false) }
                }
            }
            .padding(.horizontal, Metric.gap).frame(height: 36)
            if let drawer = model.drawer {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        switch drawer {
                        case .jobs:
                            if model.jobs.isEmpty { empty("No jobs yet", "Longer work runs here, such as training a neural texture. You can go on meanwhile.") }
                            ForEach(model.jobs.sorted { rank($0) < rank($1) }) { JobRow(model: model, job: $0) }
                        case .log:
                            if model.events.isEmpty { empty("Nothing in the log yet", "Every change to the project is listed here, with who made it.") }
                            ForEach(model.events) { EventRow(event: $0) }
                        case .agent:
                            let events = model.events.filter { $0.caller == .agent }
                            if events.isEmpty { empty("No agent has worked in this project", "When an AI agent uses Game Tools, everything it does is listed here.") }
                            ForEach(events) { EventRow(event: $0) }
                        }
                    }
                    .padding(.horizontal, Metric.gap).padding(.bottom, Metric.gap)
                }
                .frame(height: 172)
            }
        }
        .moves(.snappy(duration: 0.2), value: model.drawer)
    }
    private func running(_ job: JobStatus, named: Bool) -> some View {
        HStack(spacing: 6) {
            ProgressView(value: job.progress).frame(width: named ? 110 : 60).controlSize(.small).accessibilityLabel(job.request.resultName)
            if named { AtMost(180) { Text(job.request.resultName).lineLimit(1).truncationMode(.middle) } }
            Text(job.progress, format: .percent.precision(.fractionLength(0))).monospacedDigit().fixedSize()
        }
        .font(.callout).foregroundStyle(.secondary).help(job.request.resultName)
    }
    private func rank(_ job: JobStatus) -> Int {
        let order: [JobState: Int] = [.waitingForApproval: 0, .running: 1, .stopping: 1, .paused: 2, .queued: 3]
        return (order[job.state] ?? 4) * 100_000 - job.id
    }
    private func empty(_ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        VStack(spacing: 4) { Text(title).font(.body.weight(.medium)); Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            .frame(maxWidth: .infinity).padding(.top, 48).accessibilityElement(children: .combine)
    }
    private func title(_ item: ShellModel.Drawer) -> Text {
        switch item { case .jobs: Text("Jobs"); case .log: Text("Log"); case .agent: Text("Agent activity") }
    }
}

struct JobRow: View {
    let model: ShellModel
    let job: JobStatus
    var body: some View {
        let waiting = job.state == .waitingForApproval
        Group {
            if waiting {
                // A person decides on this text, so it is never cut off. Where it doesn't fit beside the buttons, they go below.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 11) { words; Spacer(minLength: 0); buttons }
                    VStack(alignment: .trailing, spacing: 8) { HStack(spacing: 11) { words; Spacer(minLength: 0) }; buttons }
                }
            } else {
                HStack(spacing: 11) {
                    words.layoutPriority(1)
                    Spacer(minLength: 0)
                    if job.state == .running || job.state == .stopping {
                        ProgressView(value: job.progress).frame(minWidth: 50, maxWidth: 150).accessibilityLabel(job.request.resultName)
                        Text(job.progress, format: .percent.precision(.fractionLength(0))).font(.callout.monospacedDigit()).frame(width: 38, alignment: .trailing)
                    }
                    buttons
                }
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 11).padding(.vertical, 8)
        .background(waiting ? AnyShapeStyle(.orange.opacity(0.13)) : AnyShapeStyle(.quinary), in: .rect(cornerRadius: 11))
        // Every row has the same buttons, so VoiceOver says whose they are.
        .accessibilityElement(children: .contain).accessibilityLabel(job.request.resultName)
    }

    private var words: some View {
        HStack(spacing: 11) {
            ToolMark(style: model.style(job.request.tool), size: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    AtMost(280) { Text(job.request.resultName).font(.body.weight(.semibold)).truncationMode(.middle) }.help(job.request.resultName)
                    Text(job.request.command).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                detail.font(.callout).foregroundStyle(job.state == .failed ? AnyShapeStyle(Color.failure) : AnyShapeStyle(.secondary))
                    .lineLimit(job.state == .waitingForApproval ? nil : job.state == .failed ? 3 : 1).help(detail)
                if job.state == .waitingForApproval, job.request.lane == .gpu { TrainingNote(model.trainingWarning).font(.callout) }
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 11) {
            if job.state == .waitingForApproval {
                Button("Decline") { model.perform(.cancelJob(job.id)) }.tint(.primary)
                Button("Allow this session") { model.perform(.allowSession(job.id)) }.help("Allow GPU runs up to this time limit until this project closes").tint(.primary)
                Button("Approve") { model.perform(.approve(job.id)) }.buttonStyle(.borderedProminent).tint(.attentionFill)
            } else if job.state.isFinished {
                if model.canResume(job) {
                    Button("Resume") { model.perform(.resumeJob(job.id)) }.help("Go on where this job stopped, as a new job").tint(.primary)
                }
                Button("Log") { model.perform(.showLog(job.id)) }.tint(.primary)
            } else {
                Button("Stop") { model.perform(.cancelJob(job.id)) }.disabled(job.state == .stopping).tint(.primary)
            }
        }
        .fixedSize()
    }
    private var detail: Text {
        let limit = Duration.seconds(job.request.timeLimit).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
        let disk = job.request.diskEstimate.formatted(.byteCount(style: .file))
        return switch job.state {
        case .waitingForApproval:
            switch job.request.caller {
            case .agent: Text("An agent asks to use the GPU for up to \(limit) and \(disk) on disk")
            case .cli: Text("The command line asks to use the GPU for up to \(limit) and \(disk) on disk")
            case .hand: Text("This uses the GPU for up to \(limit) and \(disk) on disk. Approve it to start.")
            }
        case .queued: Text("Waiting for its turn")
        case .running: Text(verbatim: Self.translated(job.message))
        case .paused: Text("Paused")
        case .stopping: Text("Stopping")
        case .done: Text("Finished")
        case .canceled: model.canResume(job) ? Text("Stopped. Resume goes on from there.") : Text("Canceled")
        case .failed: Text(verbatim: job.error.map { [$0.message, $0.next].compactMap(\.self).joined(separator: " ") } ?? job.message)
        }
    }

    /// Workers report in English. "Step 5 of 20" is looked up as "Step %lld of %lld".
    static func translated(_ message: String) -> String {
        let key = message.replacing(/[0-9]+/, with: "%lld")
        let form = Bundle.main.localizedString(forKey: key, value: key, table: nil)
        if form == key { return message }
        let numbers = message.matches(of: /[0-9]+/).compactMap { Int($0.output) }
        return numbers.isEmpty ? form : String(format: form, locale: .current, arguments: numbers.map { $0 as any CVarArg })
    }
}

struct EventRow: View {
    let event: ShellEvent
    var body: some View {
        HStack(spacing: 10) {
            Text(event.time).font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize().frame(minWidth: 44, alignment: .leading)
            Image(systemName: event.failed ? "exclamationmark.circle.fill" : event.caller == .agent ? "sparkles" : event.caller == .cli ? "terminal" : "hand.point.up.left")
                .foregroundStyle(event.failed ? AnyShapeStyle(Color.failure) : AnyShapeStyle(.secondary)).frame(width: 18)
                .help(who).accessibilityLabel(who)
            Text(event.text).lineLimit(2).help(event.text)
            Spacer(minLength: 0)
            Text(event.command).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
    private var who: String {
        let caller = switch event.caller { case .agent: String(localized: "Agent"); case .cli: String(localized: "Command line"); case .hand: String(localized: "You") }
        return event.failed ? "\(caller), \(String(localized: "Failure"))" : caller
    }
}

struct CommandPalette: View {
    let model: ShellModel
    @State private var query = ""
    @State private var index = 0
    @FocusState private var focused: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    private var found: [(name: String, summary: String)] {
        let words = query.split(whereSeparator: \.isWhitespace)
        return model.commands.filter { c in words.allSatisfy { "\(c.name) \(c.summary)".localizedStandardContains($0) } }
    }
    var body: some View {
        let found = found
        ZStack(alignment: .top) {
            Color.black.opacity(0.12).ignoresSafeArea().onTapGesture { model.showCommands = false }.accessibilityHidden(true)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Search every command", text: $query).textFieldStyle(.plain).font(.title3).focused($focused)
                        .onSubmit(run)
                        .onKeyPress(.downArrow) { choose(index + 1) }
                        .onKeyPress(.upArrow) { choose(index - 1) }
                }
                .padding(16)
                Divider()
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            if found.isEmpty { Text("No matching commands").foregroundStyle(.secondary).frame(height: 36) }
                            ForEach(Array(found.enumerated()), id: \.element.name) { i, command in row(command, i) }
                        }
                        .padding(8)
                    }
                    .onChange(of: index) { if found.indices.contains(index) { reader.scrollTo(found[index].name) } }
                    .onChange(of: query) { index = 0; if let first = self.found.first { reader.scrollTo(first.name) } }
                }
                .frame(height: min(330, CGFloat(max(found.count, 1)) * 38 + 16))
            }
            .frame(width: 580)
            .glassEffect(.regular, in: .rect(cornerRadius: 22))
            .padding(.top, 70)
        }
        .accessibilityAddTraits(.isModal)
        .onAppear { focused = true }
        .onExitCommand { model.showCommands = false }
        .transition(.opacity.combined(with: .scale(0.98, anchor: .top)))
    }
    private func row(_ command: (name: String, summary: String), _ i: Int) -> some View {
        let style = model.style(String(command.name.prefix { $0 != "." })), chosen = i == index
        return Button { index = i; run() } label: {
            HStack(spacing: 11) {
                ToolMark(style: style, size: 22)
                Text(command.summary).lineLimit(1).help(command.summary)
                Spacer(minLength: 0)
                Text(command.name).font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
            }
            .padding(.horizontal, 10).frame(height: 36).contentShape(.rect)
            .background(chosen ? AnyShapeStyle(style.color.opacity(0.2)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 9))
            .overlay { if chosen, contrast == .increased { RoundedRectangle(cornerRadius: 9).strokeBorder(.primary) } }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
    /// The cursor stays in the search field, so VoiceOver is told what the arrows reached.
    private func choose(_ i: Int) -> KeyPress.Result {
        index = max(0, min(i, found.count - 1))
        if found.indices.contains(index) { AccessibilityNotification.Announcement(found[index].summary).post() }
        return .handled
    }
    private func run() {
        guard found.indices.contains(index) else { return }
        model.showCommands = false
        model.perform(.run(found[index].name))
    }
}
