import GTApp
import SwiftUI

@main struct GameToolsApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var state: AppState
    @State private var phones: PhoneHost

    init() {
        let state = AppState(environment: SessionEnvironment(registry: AppState.registry, worker: AppState.bundledWorker,
                                                             catalog: .standard(), tellWaiting: ApprovalNotice.show))
        _state = State(initialValue: state)
        let phones = PhoneHost(app: state)
        _phones = State(initialValue: phones)
        delegate.state = state
        phones.begin()
    }

    var body: some Scene {
        Window("Welcome to Game Tools", id: "welcome") {
            WelcomeView(state: state).modifier(ProblemAlert(state: state))
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .restorationBehavior(.disabled)
        // The delegate opens folders from outside. Without this, SwiftUI would also make an empty window for each.
        .handlesExternalEvents(matching: [])
        .commands { AppCommands(state: state) }

        // One ordinary window for each project. Opening the same folder again brings its window forward.
        WindowGroup(for: URL.self) { $url in
            ProjectWindow(state: state, url: $url).modifier(ProblemAlert(state: state))
        }
        .defaultSize(width: 1280, height: 800)
        .windowResizability(.contentMinSize)
        // A window that macOS 27 restores never shows its toolbar and title when they come later, as they do here. Recent projects are in the welcome window.
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])

        // An asset that was taken out of the project's window. After a start, a project opens with no tabs, so these don't come back either.
        WindowGroup(for: AssetPlace.self) { $place in AssetWindow(state: state, place: place) }
            .defaultSize(width: 1100, height: 760)
            .windowResizability(.contentMinSize)
            .restorationBehavior(.disabled)
            .handlesExternalEvents(matching: [])

        Settings { SettingsView(registry: AppState.registry, phones: phones) }
            .handlesExternalEvents(matching: [])
    }
}
