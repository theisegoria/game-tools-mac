import NeuralClothKit
import SwiftUI

struct EditorRoot: View {
    let model: HostModel
    let undoManager: UndoManager
    let requests: EditorRequests
    @Environment(\.scenePhase) private var phase
    @Environment(\.appearsActive) private var windowActive

    var body: some View {
        if let studio = model.studio {
            OpenProject(studio: studio, model: model)
                .id(ObjectIdentifier(studio))
                .environment(studio)
                .environment(\.undoManager, undoManager)
                .environment(\.editorStorage, model.storage)
                .environment(\.openWindow, ToolWindows { [weak model] in
                    model?.message = String(localized: "Game Tools runs trainings as jobs. Open Jobs in the activity bar to see them.")
                })
                // The tool's playback clock stops in the background.
                .environment(\.scenePhase, model.isActive ? phase : .background)
                .tint(Theme.accent)
                .disabled(!model.isActive)
                .hosted(by: requests, isFront: windowActive && model.isActive)
        }
    }
}

/// The tool's workspace with what its main window adds around it: errors, export progress and the commands of its menus.
private struct OpenProject: View {
    @Bindable var studio: StudioModel
    let model: HostModel

    var body: some View {
        VStack(spacing: 0) {
            if model.finished != nil {
                Strip(symbol: "checkmark.seal.fill", text: String(localized: "A finished training fits this project.")) {
                    Button("Use This Model") { model.use() }
                }
            }
            if let message = model.message {
                Strip(symbol: "info.circle.fill", text: message) {
                    Button("Dismiss", systemImage: "xmark") { model.message = nil }.labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
            Workspace()
        }
        .overlay(alignment: .top) { if let export = studio.frameExport { ExportProgressView(export: export).padding(.top, 10) } }
        .alert("Something Went Wrong", isPresented: Binding(get: { studio.errorMessage != nil }, set: { if !$0 { studio.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(verbatim: studio.errorMessage ?? "") }
        .modifier(QueueQuestionAlert(place: .main))
        .toolbar { ToolbarItem(placement: .primaryAction) { MoreMenu(studio: studio) } }
        .background { Shortcuts(studio: studio) }
        // The tool shows its notes on one line, which cuts them off beside the app's sidebar.
        .onChange(of: studio.notes, initial: true) {
            guard !studio.notes.isEmpty else { return }
            model.message = studio.notes.joined(separator: "\n")
            studio.notes = []
        }
    }
}

private struct Strip<Action: View>: View {
    let symbol: String, text: String
    @ViewBuilder let action: Action

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.tint).accessibilityHidden(true)
            // No fixedSize: the app's window measures its columns at width 0, where such a text is thousands of points tall.
            Text(verbatim: text)
            Spacer(minLength: 8)
            action
        }
        .font(.callout)
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// What the tool offers only in its menu bar.
private struct MoreMenu: View {
    let studio: StudioModel

    var body: some View {
        let motions = studio.current?.project.sequences.count ?? 0
        Menu("More", systemImage: "ellipsis") {
            Button("Import Model…") { OpenPanels.importModel(studio) }
            Button("Export USD…") { OpenPanels.exportUSD(studio) }
            Button("Export Runtime…") {
                if !exportForGame(["format": "runtime"]) { OpenPanels.exportRuntime(studio) }
            }.disabled(studio.current?.model == nil)
            Divider()
            Button("Previous Frame") { studio.step(by: -1) }
            Button("Next Frame") { studio.step(by: 1) }
            Button("Next Worst Frame") { studio.jumpToNextWorstFrame() }.disabled(studio.currentTimeline == nil)
            Button("Previous Motion") { studio.cycleSequence(by: -1) }.disabled(motions < 2)
            Button("Next Motion") { studio.cycleSequence(by: 1) }.disabled(motions < 2)
        }
    }
}

/// The shortcuts that the tool's own tips name. The app keeps those it uses itself, such as Command-Shift-E.
private struct Shortcuts: View {
    let studio: StudioModel

    var body: some View {
        Group {
            Button("Train") { studio.requestTraining() }.keyboardShortcut("r")
            Button("Check Garment…") { studio.checkGarment() }.keyboardShortcut("k", modifiers: [.command, .shift])
            Button("Qualify Inputs…") { studio.showQualification = true }.keyboardShortcut("k", modifiers: [.command, .option])
            Button("Previous Frame") { studio.step(by: -1) }.keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Button("Next Frame") { studio.step(by: 1) }.keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            Button("Next Worst Frame") { studio.jumpToNextWorstFrame() }.keyboardShortcut("g").disabled(studio.currentTimeline == nil)
            Button("Previous Motion") { studio.cycleSequence(by: -1) }.keyboardShortcut("[")
            Button("Next Motion") { studio.cycleSequence(by: 1) }.keyboardShortcut("]")
            Button("Show Body") { studio.showBody.toggle() }.keyboardShortcut("b")
            Button("Skinned Garment") { studio.showNeural = false }.keyboardShortcut("1")
            Button("Neural Garment") { studio.showNeural = true }.keyboardShortcut("2").disabled(studio.current?.model == nil)
        }
        .opacity(0)
        .accessibilityHidden(true)
        ForEach(Array(HeatMap.allCases.enumerated()), id: \.element) { index, heat in
            Button { studio.heatMap = heat } label: { Text(verbatim: heat.title) }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command, .option])
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
}
