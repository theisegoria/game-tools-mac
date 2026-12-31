import AppKit
import GTCore
import HapticModule
import MaterialModule
import Observation
import SwiftUI
import TextureModule

/// The projects that are open, the recent ones, and quitting.
@MainActor @Observable public final class AppState {
    /// The same modules as in the command line.
    public static let registry = Tools.registry
    public static let bundledWorker = Bundle.main.bundleURL.appending(path: "Contents/MacOS/gametools")

    public let environment: SessionEnvironment
    /// Paths, newest first.
    public private(set) var recents: [String]
    /// Shown by the welcome window.
    public var problem: CommandError?

    /// Opens or fronts a window. The menus and views set them, because only SwiftUI can open windows.
    @ObservationIgnored public var showProject: ((URL) -> Void)? { didSet { showEarly() } }
    @ObservationIgnored public var showWelcome: (() -> Void)?
    /// Closes the window of a project whose folder is somewhere else now.
    @ObservationIgnored var hideProject: ((URL) -> Void)?
    func connect(_ openWindow: OpenWindowAction, _ dismissWindow: DismissWindowAction? = nil) {
        showWelcome = { openWindow(id: "welcome") }
        showProject = { openWindow(value: $0) }
        if let dismissWindow { hideProject = { dismissWindow(value: $0) } }
    }
    /// Asked for while the app was still starting.
    @ObservationIgnored private var early: [URL] = []
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let patience: Duration

    private final class Slot {
        var windows = 0
        var session: ProjectSession?
        /// Tells the session's folder also after someone moved or renamed it.
        var folder: FolderID?
        var opening: Task<ProjectSession, any Error>?
        var closing: Task<Void, Never>?
        /// The last closing stopped, because something could not be saved.
        var cameBack = false
    }
    private struct FolderID: Equatable {
        let device: dev_t, number: ino_t
        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path(percentEncoded: false), &info) == 0 else { return nil }
            device = info.st_dev; number = info.st_ino
        }
    }
    @ObservationIgnored private var slots: [String: Slot] = [:]
    /// Goes up when a project opens or closes, so that `sessions` can be watched.
    private var changes = 0
    /// The folder each project window shows.
    @ObservationIgnored private var windows: [UUID: String] = [:]
    private struct Screen { weak var window: NSWindow? }
    @ObservationIgnored private var screens: [UUID: Screen] = [:]

    public init(environment: SessionEnvironment, defaults: UserDefaults = .standard, patience: Duration = .seconds(3)) {
        self.environment = environment; self.defaults = defaults; self.patience = patience
        recents = Self.unique(defaults.stringArray(forKey: "recentProjects") ?? [])
    }

    public var sessions: [ProjectSession] { _ = changes; return slots.values.compactMap(\.session).sorted { $0.model.projectName < $1.model.projectName } }

    /// One spelling for each folder, so a project never gets two windows: links followed, `/private/tmp` and not `/tmp`,
    /// letter case as on disk, and a slash at the end. A folder that doesn't exist gets the real path of the part that does.
    public static func address(_ url: URL) -> URL {
        func real(_ path: String) -> String? {
            guard let found = realpath(path, nil) else { return nil }
            defer { free(found) }
            return String(cString: found)
        }
        var path = real(url.path(percentEncoded: false)) ?? url.standardizedFileURL.path(percentEncoded: false), missing: [String] = []
        while path.count > 1 {
            if let found = real(path) { path = found; break }
            missing.insert((path as NSString).lastPathComponent, at: 0)
            path = (path as NSString).deletingLastPathComponent
        }
        return missing.reduce(URL(filePath: path, directoryHint: .isDirectory)) { $0.appending(path: $1, directoryHint: .isDirectory) }
    }
    private static func unique(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        return paths.map { address(URL(filePath: $0, directoryHint: .isDirectory)).path(percentEncoded: false) }.filter { seen.insert($0).inserted }
    }

    // MARK: Windows

    public enum Arrival: Equatable { case here(URL), elsewhere(URL), gone }

    /// Each project window asks this first. macOS also restores windows, perhaps with a folder in another spelling,
    /// one that another window shows already, or one that is gone.
    public func windowOpened(_ id: UUID, at url: URL?) -> Arrival {
        guard let url = url.map(Self.address), Self.hasProject(url) else { return .gone }
        let key = url.path(percentEncoded: false)
        if windows.contains(where: { $0.key != id && $0.value == key }) { return .elsewhere(url) }
        windows[id] = key
        return .here(url)
    }
    public func windowGone(_ id: UUID) { windows[id] = nil; screens[id] = nil }
    func window(_ id: UUID, is window: NSWindow) { screens[id] = Screen(window: window) }

    /// False when no window shows the folder. SwiftUI must not be asked for a folder that has a window: it may answer with one that
    /// is just closing. That window would find the first one, close again and ask again, without end.
    private func bringForward(_ url: URL) -> Bool {
        let key = Self.address(url).path(percentEncoded: false)
        guard let id = windows.first(where: { $0.value == key })?.key else { return false }
        // One that is still opening comes to the front by itself.
        guard let screen = screens[id] else { return true }
        guard let window = screen.window else { windowGone(id); return false }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        return true
    }
    public var hasWindows: Bool { !windows.isEmpty }
    private static func hasProject(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appending(path: "project.json").path(percentEncoded: false))
    }

    // MARK: Open

    /// Each window calls this once, and `windowClosed` once.
    public func session(at url: URL) async throws -> ProjectSession {
        let url = Self.address(url), key = url.path(percentEncoded: false)
        let slot = slots[key] ?? Slot()
        slots[key] = slot
        slot.windows += 1
        await slot.closing?.value
        if let session = slot.session { return session }
        let task = slot.opening ?? Task { [environment, patience] in
            var deadline = ContinuousClock.now + patience, hidden = false
            while true {
                do { return try await ProjectSession.open(at: url, environment: environment) } catch let error as CommandError where error.code == "project.locked" {
                    // This app itself may have it open, under the name it had before it was moved.
                    if !hidden, let earlier = movedSession(to: url) {
                        hidden = true
                        deadline = .now + patience
                        forget(earlier.root.path(percentEncoded: false))
                        hideProject?(earlier.root)
                    }
                    // The command line holds a project only for a moment.
                    guard .now < deadline else { throw error }
                    try await Task.sleep(for: .milliseconds(100))
                }
            }
        }
        slot.opening = task
        do {
            let session = try await task.value
            slot.opening = nil
            slot.session = session
            changes += 1
            slot.folder = FolderID(url)
            remember(key)
            return session
        } catch {
            slot.opening = nil
            slot.windows -= 1
            if slot.windows <= 0 { slots[key] = nil }
            throw error
        }
    }

    /// With edits that are not saved, the old window stays, because closing it would lose them.
    private func movedSession(to url: URL) -> ProjectSession? {
        guard let folder = FolderID(url) else { return nil }
        return slots.values.first { $0.folder == folder && $0.session.map { !Self.hasProject($0.root) && $0.isIdle } == true }?.session
    }

    /// Saves first when the person asked for it. If that fails, the window comes back with the edits.
    @discardableResult
    public func windowClosed(_ session: ProjectSession) -> Task<Void, Never> {
        let key = Self.address(session.root).path(percentEncoded: false)
        guard let slot = slots[key] else { return Task {} }
        slot.windows -= 1
        guard slot.windows <= 0 else { return Task {} }
        let choice = session.closeChoice
        session.closeChoice = nil
        slot.cameBack = false
        // Assets in windows of their own are still on screen until this is through.
        session.isLeaving = true
        let task = Task {
            defer { slot.closing = nil; session.isLeaving = false }
            if choice == .discard { session.discardAll() }
            // Without an answer nothing is thrown away either.
            if !session.unsaved.isEmpty {
                let saved = choice == .save ? await session.saveAll() : false
                if !saved { return comeBack(slot, session) }
            }
            // A window may have come back while saving.
            guard slot.windows <= 0 else { return }
            // The session stays here until it is closed, so that quitting waits for its last edit.
            guard await session.close() else { return comeBack(slot, session) }
            slot.session = nil
            changes += 1
            if slot.windows <= 0 { slots[key] = nil }
        }
        slot.closing = task
        return task
    }

    /// Something could not be saved. A window with one asset may have been closed while that was tried.
    private func comeBack(_ slot: Slot, _ session: ProjectSession) {
        slot.cameBack = true
        for id in session.model.apart { session.model.showApart(id) }
        show(session.root)
    }

    /// For a window with one asset. It never opens a project.
    func openSession(at url: URL) -> ProjectSession? { slots[Self.address(url).path(percentEncoded: false)]?.session }

    // MARK: New, open, recent

    public func newProject() {
        Task {
            guard let url = await FilePanels.newProject() else { return }
            await create(url)
        }
    }

    public func create(_ url: URL) async {
        let answer = await environment.registry.run("project.init", input: ["folder": .string(url.path(percentEncoded: false))],
                                                    context: CommandContext(caller: .hand, project: nil, jobs: nil))
        if let error = answer.error { problem = error.inWords } else { open(url) }
    }

    public func openProject() {
        Task {
            guard let url = await FilePanels.projectToOpen() else { return }
            open(url)
        }
    }

    public func open(_ url: URL) {
        guard Self.hasProject(url) else {
            forget(Self.address(url).path(percentEncoded: false))
            problem = CommandError("project.notFound", String(localized: "There is no project in \(url.lastPathComponent)."),
                                   next: String(localized: "Choose a folder with a project.json, or make a new project."))
            return
        }
        show(Self.address(url))
    }

    /// Folders from the Finder, the Dock or `open -a`.
    public func openFromOutside(_ urls: [URL]) {
        problem = nil
        for url in urls where url.isFileURL { open(url) }
        // The message needs a window to appear in.
        if problem != nil, slots.isEmpty { showWelcome?() }
    }

    func show(_ url: URL) {
        if bringForward(url) { return }
        if let showProject { showProject(url) } else { early.append(url) }
    }
    private func showEarly() {
        guard showProject != nil, !early.isEmpty else { return }
        let urls = early
        early = []
        // Not while SwiftUI is still making its menus or a view.
        Task { for url in urls { show(url) } }
    }

    private func remember(_ path: String) { store([path] + recents.filter { $0 != path }) }
    private func forget(_ path: String) { store(recents.filter { $0 != path }) }
    public func clearRecents() { store([]) }
    private func store(_ paths: [String]) {
        recents = Array(Self.unique(paths).prefix(10))
        defaults.set(recents, forKey: "recentProjects")
    }

    // MARK: Quit

    public struct QuitQuestion: Equatable {
        /// Names of files with unsaved edits.
        public let unsaved: [String]
        public let jobs: Int
        public var title: String {
            unsaved.isEmpty ? String(localized: "Quit Game Tools?") : String(localized: "Save your changes before quitting?")
        }
        public var message: String {
            var parts: [String] = []
            if !unsaved.isEmpty { parts.append(String(localized: "Unsaved: \(unsaved.formatted()).")) }
            if jobs > 0 { parts.append(String(localized: "\(jobs) jobs keep running after you quit. Their results join the project when you open it again.")) }
            return parts.joined(separator: "\n\n")
        }
    }

    /// nil when there is nothing to say.
    public var quitQuestion: QuitQuestion? {
        let names = sessions.flatMap { s in s.unsaved.map(s.name(of:)) }.sorted()
        let jobs = sessions.reduce(0) { $0 + $1.runningJobs }
        return names.isEmpty && jobs == 0 ? nil : QuitQuestion(unsaved: names, jobs: jobs)
    }

    /// Returns false when something could not be saved. Then the app must stay open.
    public func prepareToQuit(save: Bool) async -> Bool {
        // A window that was closed a moment ago may still be saving.
        while let slot = slots.values.first(where: { $0.closing != nil }) {
            await slot.closing?.value
            if slot.cameBack { return false }
        }
        // Every last edit first, so that a project is closed only when all of them can be.
        for session in sessions { guard await session.settle() else { return false } }
        for session in sessions {
            if save { guard await session.saveAll() else { return false } } else { session.discardAll() }
        }
        for session in sessions { guard await session.close() else { return false } }
        slots = [:]
        return true
    }
}

/// Command-Q, the Dock menu and logging out all come through here.
@MainActor public final class AppDelegate: NSObject, NSApplicationDelegate {
    public var state: AppState?

    /// AppKit calls this at launch and later. At launch, SwiftUI's windows come a moment after it.
    public func application(_ application: NSApplication, open urls: [URL]) {
        Task { state?.openFromOutside(urls) }
    }

    /// A project's window has tabs of its own. The system's would be a second row of them, with menu items that say nearly the same.
    public func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        #if DEBUG
        // To look at the other appearance without changing the system's: --args -GTAppearance dark
        if let name = UserDefaults.standard.string(forKey: "GTAppearance") { NSApp.appearance = NSAppearance(named: name == "dark" ? .darkAqua : .aqua) }
        #endif
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let state else { return .terminateNow }
        // Only a clear no throws edits away.
        var save = true
        if let question = state.quitQuestion {
            let alert = NSAlert()
            alert.messageText = question.title
            alert.informativeText = question.message
            if question.unsaved.isEmpty {
                alert.addButton(withTitle: String(localized: "Quit"))
                alert.addButton(withTitle: String(localized: "Cancel"))
                guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
            } else {
                alert.addButton(withTitle: String(localized: "Save"))
                alert.addButton(withTitle: String(localized: "Cancel"))
                alert.addButton(withTitle: String(localized: "Don't Save")).hasDestructiveAction = true
                switch alert.runModal() {
                case .alertFirstButtonReturn: break
                case .alertThirdButtonReturn: save = false
                default: return .terminateCancel
                }
            }
        }
        Task {
            let ready = await state.prepareToQuit(save: save)
            sender.reply(toApplicationShouldTerminate: ready)
        }
        return .terminateLater
    }
}
