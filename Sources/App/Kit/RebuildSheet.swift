import GTCore
import GTShell
import SwiftUI

/// Lists what is out of date and rebuilds the chosen ones. It closes when the run begins, because a training is approved in Jobs.
struct RebuildSheet: View {
    let all: RebuildAll
    let model: ShellModel
    let start: (Set<String>) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var left: Set<String> = []

    private var chosen: [RebuildAll.Item] { all.items.filter { $0.canRebuild && !left.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Rebuild What Is Out of Date").font(.title3.weight(.semibold))
                Text("Each one is made again in its place, sources first. Edits you made by hand are replaced. You can undo every step.").foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(20)
            Divider()
            list.frame(maxWidth: .infinity).frame(height: 300)
            Divider()
            footer.padding(20)
        }
        .frame(width: 580)
        .task { await all.load() }
    }

    @ViewBuilder private var list: some View {
        if let problem = all.problem {
            ContentUnavailableView("The list can't be read", systemImage: "exclamationmark.triangle", description: Text(verbatim: problem))
        } else if all.items.isEmpty {
            if all.isLoading { ProgressView().frame(maxHeight: .infinity).accessibilityLabel("Working") } else {
                ContentUnavailableView("Everything is up to date", systemImage: "checkmark.circle", description: Text("Nothing has to be rebuilt."))
            }
        } else {
            List(all.items) { item in
                HStack(spacing: 11) {
                    if !all.isRunning {
                        Toggle(isOn: Binding(get: { item.canRebuild && !left.contains(item.id) }, set: { if $0 { left.remove(item.id) } else { left.insert(item.id) } })) {
                            Text(verbatim: item.asset.name)
                        }
                        .labelsHidden().disabled(!item.canRebuild)
                    }
                    ToolMark(style: model.style(model.asset(item.id)?.tool ?? ""), size: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: item.asset.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(item.asset.name)
                        detail(item).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if all.isRunning, item.isChosen { state(item) }
                }
                .padding(.vertical, 3)
                .accessibilityElement(children: .contain).accessibilityLabel(item.asset.name)
            }
        }
    }

    private func detail(_ item: RebuildAll.Item) -> Text {
        if let problem = item.asset.problem { return Text(verbatim: [problem.message, problem.next].compactMap(\.self).joined(separator: " ")) }
        if all.isRunning {
            switch item.state {
            case .skipped(let why), .failed(let why): return Text(verbatim: why)
            case .needsApproval: return Text("Waits for your approval in Jobs")
            default: break
            }
        }
        guard let limit = item.asset.timeLimit else { return item.asset.follows ? Text("After its source, takes a moment") : Text("Takes a moment") }
        let time = Duration.seconds(limit).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
        let disk = (item.asset.diskEstimate ?? 0).formatted(.byteCount(style: .file))
        return item.asset.gpu ? Text("Training: up to \(time) on the GPU, \(disk) on disk") : Text("Up to \(time), \(disk) on disk")
    }

    @ViewBuilder private func state(_ item: RebuildAll.Item) -> some View {
        switch item.state {
        case .waiting: Text("Not started").foregroundStyle(.secondary)
        case .running: ProgressView(value: item.progress).frame(width: 90).accessibilityLabel(item.asset.name)
        case .needsApproval: Image(systemName: "hand.raised.fill").foregroundStyle(.orange).accessibilityHidden(true)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Finished")
        case .skipped: Image(systemName: "minus.circle").foregroundStyle(.secondary).accessibilityLabel("Skipped in this run")
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red).accessibilityLabel("Could not be rebuilt")
        }
    }

    private var footer: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            let trainings = chosen.count(where: \.asset.gpu), disk = chosen.compactMap(\.asset.diskEstimate).reduce(0, +)
            VStack(alignment: .leading, spacing: 2) {
                if trainings > 0, !all.isRunning { Text("Trainings: \(trainings). Each one asks you first.") }
                if disk > 0, !all.isRunning { Text("Space needed: up to \(disk.formatted(.byteCount(style: .file)))").foregroundStyle(.secondary) }
            }
            .font(.callout)
            Spacer()
            Button("Close", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            if all.isRunning {
                Button("Stop Rebuilding") { all.cancel() }.disabled(all.isCanceling)
            } else {
                Button("Rebuild \(chosen.count)") { start(Set(chosen.map(\.id))); dismiss() }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(chosen.isEmpty || all.isLoading)
            }
        }
    }
}

extension ProjectSession {
    func openRebuildAll() {
        guard !isCovered else { return }
        if rebuildAll?.isRunning != true { rebuildAll = RebuildAll(self) }
        showSheetForRebuild()
    }

    /// Runs on when the sheet closes. At the end it only speaks up when something failed.
    func startRebuildAll(_ chosen: Set<String>) {
        guard let all = rebuildAll, !all.isRunning else { return }
        all.start(chosen)
        guard all.isRunning else { return }
        if all.items.contains(where: { $0.isChosen && $0.asset.job }) { model.showJobs() }
        Task {
            await all.finish()
            let failed = all.items.filter { if case .failed = $0.state { $0.isChosen } else { false } }
            guard !failed.isEmpty else { return }
            let lines = failed.map { item in if case .failed(let why) = item.state { "\(item.asset.name): \(why)" } else { item.asset.name } }
            tell(String(localized: "Not everything was rebuilt"), lines.prefix(5).joined(separator: "\n"))
        }
    }
}
