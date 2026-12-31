import AppKit
import GTCore
import GTShell
import SwiftUI

/// One project's window.
public struct ProjectWindow: View {
    let state: AppState
    /// The folder this window was opened for.
    @Binding var url: URL?
    @State private var id = UUID()
    @State private var session: ProjectSession?
    @State private var failure: CommandError?
    @State private var attempt = 0
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.appearsActive) private var active

    public init(state: AppState, url: Binding<URL?>) { self.state = state; _url = url }

    public var body: some View {
        Group {
            if let session {
                ProjectContent(session: session)
            } else if let failure {
                failed(failure)
            } else {
                ProgressView("Opening…").frame(minWidth: 480, minHeight: 320)
            }
        }
        .background(WindowFinder { [id] in state.window(id, is: $0) })
        .task(id: attempt) { await open() }
        .onAppear {
            state.connect(openWindow, dismissWindow)
            LaunchTime.windowAppeared()
        }
        .onDisappear {
            state.windowGone(id)
            if let session { state.windowClosed(session) }
            session = nil
        }
        // A change made while the app was in the background shows at once.
        .onChange(of: active) { if active { session?.needsRefresh(.all) } }
    }

    private func open() async {
        guard session == nil else { return }
        failure = nil
        let address: URL
        switch state.windowOpened(id, at: url) {
        case .here(let found): address = found
        case .elsewhere(let found):
            // Without its value, only the first window answers to the folder.
            self.url = nil
            dismissWindow()
            dismissWindow(id: "welcome")
            return state.show(found)
        case .gone:
            dismissWindow()
            if !state.hasWindows { state.showWelcome?() }
            return
        }
        // The first window for a folder is found by this value, so it needs the usual spelling.
        if url != address { url = address }
        do {
            let opened = try await state.session(at: address)
            // The window may have closed meanwhile.
            if Task.isCancelled { state.windowClosed(opened) } else { session = opened; dismissWindow(id: "welcome") }
        } catch { failure = CommandError(wrapping: error) }
    }

    private func failed(_ error: CommandError) -> some View {
        let name = url?.lastPathComponent ?? ""
        let locked = error.code == "project.locked"
        return ContentUnavailableView {
            Label(locked ? String(localized: "\(name) is open somewhere else") : String(localized: "\(name) can't be opened"),
                  systemImage: locked ? "lock" : "exclamationmark.triangle")
        } description: {
            Text(locked ? String(localized: "Another copy of Game Tools or a command is using it. Only one of them can write at a time. Close the other one, then try again.")
                 : ProjectSession.words(error))
        } actions: {
            Button("Try Again") { attempt += 1 }.buttonStyle(.borderedProminent)
            Button("Open Another Project…") { state.openProject() }
        }
        .frame(minWidth: 480, minHeight: 320)
        .navigationTitle(name)
    }
}

/// The designed window, with the questions and sheets around it.
struct ProjectContent: View {
    @Bindable var session: ProjectSession
    @Environment(\.openWindow) private var openWindow
    @State private var dropping = false

    var body: some View {
        ShellWindow(model: session.model)
            .dropDestination(for: URL.self) { files, _ in session.importFiles(files.filter(\.isFileURL)) }
            .onDropSessionUpdated { drop in
                dropping = switch drop.phase { case .entering, .active: true; default: false }
            }
            .overlay {
                if dropping { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.tint, lineWidth: 3).padding(4).allowsHitTesting(false) }
            }
            .focusedSceneValue(session)
            .modifier(Covers(session: session, place: .project))
            .onAppear { session.model.showApart = { openWindow(value: AssetPlace(project: session.root, asset: $0)) } }
            .dismissalConfirmationDialog("Save your changes before closing?", shouldPresent: session.hasUnsaved) {
                Button("Save") { session.closeChoice = .save }.keyboardShortcut(.defaultAction)
                Button("Don't Save", role: .destructive) { session.closeChoice = .discard }
                Button("Cancel", role: .cancel) { session.closeChoice = nil }
            } message: {
                Text("Unsaved: \(session.unsavedNames.formatted()).")
            }
    }
}

/// One asset in a window of its own, without the project around it.
public struct AssetWindow: View {
    let state: AppState
    let place: AssetPlace?
    @Environment(\.dismissWindow) private var dismissWindow
    public init(state: AppState, place: AssetPlace?) { self.state = state; self.place = place }

    public var body: some View {
        if let place, let session = state.openSession(at: place.project) {
            AssetContent(session: session, place: place)
        } else {
            Color.clear.frame(minWidth: 480, minHeight: 320).onAppear { dismissWindow() }
        }
    }
}

private struct AssetContent: View {
    let session: ProjectSession
    let place: AssetPlace
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        let id = place.asset, isHere = session.model.apart.contains(id)
        AssetWindowView(model: session.model, id: id)
            .disabled(session.isLeaving)
            .focusedSceneValue(session)
            .modifier(Covers(session: session, place: .asset(id), isEdited: session.hasUnsaved(id)))
            .dismissalConfirmationDialog("Save the changes to \(session.name(of: id))?", shouldPresent: isHere && !session.isLeaving && session.hasUnsaved(id)) {
                Button("Save") { session.closeChoices[id] = .save }.keyboardShortcut(.defaultAction)
                Button("Don't Save", role: .destructive) { session.closeChoices[id] = .discard }
                Button("Cancel", role: .cancel) { session.closeChoices[id] = nil }
            } message: { Text("Your edits are lost if you don't save them.") }
            // The asset went back to a tab or left the project, or the project was closed.
            .onChange(of: isHere, initial: true) {
                guard !isHere else { return }
                var now = Transaction()
                // Also while an alert is still on its way out.
                now.dismissBehavior = .destructive
                withTransaction(now) { dismissWindow(value: place) }
            }
            .onDisappear { session.windowClosed(of: id) }
    }
}

/// What the app puts over a window: questions, forms and logs. It also tells the session about the window.
private struct Covers: ViewModifier {
    let session: ProjectSession
    let place: WindowPlace
    var isEdited: Bool?
    func body(content: Content) -> some View {
        content
            .background { WindowWatch(session: session, place: place, isEdited: isEdited) }
            .modifier(Questions(session: session, place: place, layer: .window))
            .sheet(item: Binding(get: { session.hasSheet(place) ? session.form : nil }, set: { if $0 == nil { session.form = nil } })) {
                CommandForm(form: $0).modifier(Questions(session: session, place: place, layer: .sheet))
            }
            .sheet(item: Binding(get: { session.hasSheet(place) ? session.log : nil }, set: { if $0 == nil { session.log = nil } })) {
                JobLogView(log: $0).modifier(Questions(session: session, place: place, layer: .sheet))
            }
            .sheet(item: Binding(get: { session.hasSheet(place) ? session.variations : nil }, set: { if $0 == nil { session.variations = nil } })) {
                VariationsView(variations: $0).modifier(Questions(session: session, place: place, layer: .sheet))
            }
            .sheet(item: Binding(get: { session.hasSheet(place) ? session.versions : nil }, set: { if $0 == nil { session.versions = nil } })) {
                VersionsView(versions: $0).modifier(Questions(session: session, place: place, layer: .sheet))
            }
            .sheet(isPresented: Binding(get: { session.showsRebuildAll && session.sheetPlace == place }, set: { session.showsRebuildAll = $0 })) {
                if let all = session.rebuildAll {
                    RebuildSheet(all: all, model: session.model, start: session.startRebuildAll).modifier(Questions(session: session, place: place, layer: .sheet))
                }
            }
    }
}

/// The question on screen, over the window or over the sheet that covers it.
private struct Questions: ViewModifier {
    let session: ProjectSession
    let place: WindowPlace
    let layer: ProjectSession.Layer
    func body(content: Content) -> some View {
        let question = session.question(at: place, on: layer)
        content.alert(question?.title ?? "", isPresented: Binding(get: { session.question(at: place, on: layer) != nil }, set: { _ in }), presenting: question) { question in
            ForEach(question.choices) { choice in
                let button = Button(choice.title, role: choice.role) { session.answer(question, choice) }
                // The others get no shortcut at all, not nil: Return must not press a button that deletes.
                if choice.isDefault { button.keyboardShortcut(.defaultAction) } else { button }
            }
        } message: { Text($0.message) }
    }
}

/// Hands over the window that the view is in.
private struct WindowFinder: NSViewRepresentable {
    let found: (NSWindow) -> Void
    func makeNSView(context: Context) -> Finder { Finder(found) }
    func updateNSView(_ view: Finder, context: Context) {}

    final class Finder: NSView {
        private let found: (NSWindow) -> Void
        init(_ found: @escaping (NSWindow) -> Void) { self.found = found; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { found(window) }
        }
    }
}

/// Tells the session of its window: whether it is in front, and when a sheet that is not the app's own opens and closes, one of a
/// studio's editor. An asset's own window also gets the dot for unsaved edits.
private struct WindowWatch: NSViewRepresentable {
    let session: ProjectSession
    let place: WindowPlace
    let isEdited: Bool?
    func makeNSView(context: Context) -> Watch { Watch(session, place) }
    func updateNSView(_ view: Watch, context: Context) { view.isEdited = isEdited }

    final class Watch: NSView {
        private let session: ProjectSession
        private let place: WindowPlace
        private var observers: [any NSObjectProtocol] = []
        /// The sheets on the window, and whether each is the app's own.
        private var sheets: [ObjectIdentifier: Bool] = [:]
        var isEdited: Bool? { didSet { showEdited() } }
        init(_ session: ProjectSession, _ place: WindowPlace) { self.session = session; self.place = place; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers = []
            sheets = [:]
            guard let window else { return }
            session.peers[place] = ScreenWindow(window)
            for name in [NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification] {
                // The window's list is right only after the notification.
                observe(name, window) { $0.look() }
            }
            observe(NSWindow.didBecomeMainNotification, window) { $0.session.cameToFront($0.place) }
            if window.isMainWindow { session.cameToFront(place) }
            showEdited()
            look()
        }
        private func observe(_ name: Notification.Name, _ window: NSWindow, _ action: @escaping @MainActor (Watch) -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in self.map(action) }
            })
        }
        private func showEdited() { if let isEdited, let window, window.isDocumentEdited != isEdited { window.isDocumentEdited = isEdited } }
        private func look() {
            let isOwn = session.hasSheet(place) || session.question(at: place, on: .window) != nil
            var now: [ObjectIdentifier: Bool] = [:]
            for sheet in window?.sheets ?? [] { now[ObjectIdentifier(sheet)] = sheets[ObjectIdentifier(sheet)] ?? isOwn }
            sheets = now
            session.setStudioSheet(now.values.contains(false), on: place)
        }
    }
}

struct JobLogView: View {
    let log: JobLog
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Log of \(log.job.request.resultName)").font(.headline)
            ScrollView {
                Text(verbatim: text).font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .defaultScrollAnchor(.bottom).defaultScrollAnchor(.top, for: .alignment)
            .background(.quinary, in: .rect(cornerRadius: 10))
            .accessibilityLabel("Log text")
            HStack {
                Button("Show in Finder") { FilePanels.showInFinder([log.file]) }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 640, height: 440)
        .onExitCommand { dismiss() }
        .task {
            let file = log.file
            let read = await Task.detached { JobLog.tail(file) }.value
            text = read.isEmpty ? String(localized: "This job wrote nothing to its log.") : read
        }
    }
}
