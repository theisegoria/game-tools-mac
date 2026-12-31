import SwiftUI

public struct WelcomeView: View {
    let state: AppState
    @Environment(\.openWindow) private var openWindow
    public init(state: AppState) { self.state = state }

    public var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                // An app icon has an empty edge around it, a tenth of its width. Without that it lines up with the text.
                Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 68, height: 68).padding(-7).accessibilityHidden(true)
                Text("Game Tools").font(.largeTitle.weight(.bold))
                Text("Everything you make for your game, in one project.").foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button { state.newProject() } label: { Label("New Project…", systemImage: "plus").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                Button { state.openProject() } label: { Label("Open Project…", systemImage: "folder").frame(maxWidth: .infinity) }
            }
            .controlSize(.large)
            .padding(28).frame(width: 290)
            Divider()
            Group {
                if state.recents.isEmpty {
                    ContentUnavailableView("No recent projects", systemImage: "square.stack.3d.up",
                                           description: Text("Make a project, then drop a photo on it. Game Tools turns it into a material."))
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(state.recents, id: \.self) { path in
                                let url = URL(filePath: path, directoryHint: .isDirectory)
                                RecentRow(url: url) { state.open(url) }
                            }
                        }
                        .padding(12)
                    }
                    .accessibilityElement(children: .contain).accessibilityLabel("Recent projects")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 760, height: 440)
        .onAppear {
            state.connect(openWindow)
            LaunchTime.windowAppeared()
        }
    }
}

/// Shows what went wrong with opening or making a project, wherever that was asked.
public struct ProblemAlert: ViewModifier {
    @Bindable var state: AppState
    public init(state: AppState) { self.state = state }
    public func body(content: Content) -> some View {
        content.alert(state.problem?.message ?? "", isPresented: Binding(get: { state.problem != nil }, set: { if !$0 { state.problem = nil } })) {
            Button("OK") { state.problem = nil }
        } message: { Text(state.problem?.next ?? "") }
    }
}
