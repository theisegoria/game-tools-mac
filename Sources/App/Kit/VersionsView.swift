import GTCore
import GTShell
import SwiftUI

/// The sheet with the kept states of an asset. A person names the present one, or goes back to an earlier one.
struct VersionsView: View {
    @Bindable var versions: VersionsSession
    @Environment(\.dismiss) private var dismiss
    @FocusState private var onName: Bool

    private var style: ToolStyle { versions.session.model.style(versions.asset.tool) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Versions of \(versions.asset.name)").font(.title3.weight(.semibold)).lineLimit(2)
                Text("Give the state it has now a name, to go back to it later.").font(.callout).foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], 20).padding(.bottom, 12)
            HStack(spacing: 10) {
                TextField("Name of the version", text: $versions.name, prompt: Text("Before the client call"))
                    .textFieldStyle(.roundedBorder).labelsHidden().focused($onName).onSubmit(keep)
                Button("Keep", action: keep).buttonStyle(.borderedProminent).disabled(!versions.canKeep)
            }
            .padding(.horizontal, 20).padding(.bottom, 14)
            Divider()
            list.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            bar
        }
        // The smallest project window is 620 high.
        .frame(minWidth: 460, idealWidth: 540, maxWidth: 800, minHeight: 360, idealHeight: 480, maxHeight: 900)
        .presentationSizing(.fitted)
        .interactiveDismissDisabled(versions.isWorking)
        .task { await versions.read(); onName = true }
        .onDisappear { versions.close() }
        .confirmationDialog("Remove the version “\(versions.removing?.name ?? "")”?",
                            isPresented: Binding(get: { versions.removing != nil }, set: { if !$0 { versions.removing = nil } }), presenting: versions.removing) { version in
            Button("Remove", role: .destructive) { Task { await versions.remove(version) } }
        } message: { _ in Text("The asset stays as it is. You can't go back to this version afterwards.") }
    }

    private func keep() { Task { if await versions.keep() { onName = true } } }

    @ViewBuilder private var list: some View {
        if versions.versions.isEmpty {
            if versions.isRead {
                ContentUnavailableView("No Versions Yet", systemImage: "clock.arrow.circlepath",
                                       description: Text("Type a name above and press Keep before you try something new. You can come back to it at any time."))
            } else { Color.clear }
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(versions.versions) { version in
                        VersionRow(version: version, picture: versions.pictures[version.sha256], style: style, isCurrent: versions.isCurrent(version), isWorking: versions.isWorking,
                                   goBack: { Task { await versions.goBack(to: version) } }, remove: { versions.removing = version })
                        if version.id != versions.versions.last?.id { Divider().padding(.leading, 68) }
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 6)
            }
        }
    }

    private var bar: some View {
        HStack(spacing: 10) {
            if versions.isWorking { ProgressView().controlSize(.small).accessibilityLabel("Working") }
            if let problem = versions.problem {
                Label { Text(problem).lineLimit(3).textSelection(.enabled) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.failure) }.help(problem)
            } else if !versions.versions.isEmpty {
                Text("After going back, Undo returns to the state before.").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Close", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).disabled(versions.isWorking)
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }
}

private struct VersionRow: View {
    let version: AssetVersion
    let picture: CGImage?
    let style: ToolStyle
    let isCurrent: Bool
    let isWorking: Bool
    let goBack: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Rectangle().fill(style.color.opacity(0.12))
                if let picture { Image(decorative: picture, scale: 2).resizable().aspectRatio(contentMode: .fill) } else { Image(systemName: style.symbol).font(.title3).foregroundStyle(style.ink.opacity(0.4)) }
            }
            .frame(width: 56, height: 56).clipShape(.rect(cornerRadius: 8)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: version.name).font(.body.weight(.medium)).lineLimit(2).help(version.name)
                Text(version.date, format: .dateTime.year().month().day().hour().minute()).font(.callout).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if isCurrent { Label("Current version", systemImage: "checkmark").font(.callout).foregroundStyle(.secondary) }
            else { Button("Go Back", action: goBack).accessibilityLabel("Go back to \(version.name)") }
            Button("Remove", systemImage: "trash", role: .destructive, action: remove).labelStyle(.iconOnly).buttonStyle(.borderless)
                .help("Remove this version").accessibilityLabel("Remove the version \(version.name)")
        }
        .disabled(isWorking)
        .padding(.vertical, 8)
    }
}
