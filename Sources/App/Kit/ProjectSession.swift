import Foundation
import GTCore
import GTShell
import LinkModule
import Observation
import StudioEditors
import SwiftUI

/// What a session needs from outside. Tests pass their own.
@MainActor public struct SessionEnvironment {
    public var registry: CommandRegistry
    /// The bundled `gametools`, which runs jobs so that they survive the app.
    public var worker: URL
    /// nil means the shared one, or GAMETOOLS_STATE_DIR.
    public var stateFolder: URL?
    public var catalog: EditorCatalog
    /// Called when the command line or an agent asks for the GPU.
    public var tellWaiting: (JobStatus, _ project: String) -> Void
    /// Asks the person where a copy goes. nil when they cancel.
    public var placeForCopy: @MainActor (_ fileName: String) async -> URL? = FilePanels.placeForCopy
    /// Where Settings keeps what fills in the forms.
    public var defaults = UserDefaults.standard
    public init(registry: CommandRegistry, worker: URL, stateFolder: URL? = nil, catalog: EditorCatalog,
                tellWaiting: @escaping (JobStatus, _ project: String) -> Void = { _, _ in }) {
        self.registry = registry; self.worker = worker; self.stateFolder = stateFolder; self.catalog = catalog; self.tellWaiting = tellWaiting
    }
}

/// One open project: it owns the project lock, runs every command, and fills the window's model.
@MainActor @Observable public final class ProjectSession: Identifiable {
    public let root: URL
    public let model = ShellModel()
    /// Asked and not answered yet, in order.
    public internal(set) var questions: [Question] = [] { didSet { showQuestion() } }
    /// The ones on screen, one for each window. Between two questions a window has none for a moment, because SwiftUI ignores new data
    /// while an alert is up.
    public private(set) var onScreen: [WindowPlace: Question] = [:]
    public var shown: Question? { onScreen[.project] ?? onScreen.values.first }
    @ObservationIgnored private var betweenQuestions: Set<WindowPlace> = []
    public var form: CommandFormModel?
    public var log: JobLog?
    /// The last run of Rebuild All, and whether its sheet is open.
    var rebuildAll: RebuildAll?
    var showsRebuildAll = false
    var variations: VariationsSession?
    var versions: VersionsSession?
    /// The window that `form` or `log` is over.
    public private(set) var sheetPlace = WindowPlace.project
    /// The windows with a sheet of a studio's own editor, perhaps with something typed in it. The windows keep this right.
    public private(set) var studioSheets: Set<WindowPlace> = []
    /// The one of the project's main window.
    public var hasStudioSheet: Bool { get { studioSheets.contains(.project) } set { setStudioSheet(newValue, on: .project) } }
    public func setStudioSheet(_ isOpen: Bool, on place: WindowPlace) {
        guard isOpen != studioSheets.contains(place) else { return }
        if isOpen { studioSheets.insert(place); return }
        studioSheets.remove(place)
        if studioSheets.isEmpty {
            let actions = afterSheets
            afterSheets = []
            for action in actions { action() }
        }
        // What was held back until now.
        needsRefresh(.assets)
    }
    /// The window in front. The windows keep this right.
    public private(set) var frontPlace = WindowPlace.project
    /// Of all open projects, the iPhone app shows the one that was in front last.
    private(set) var lastInFront = Date.now
    public func cameToFront(_ place: WindowPlace) {
        lastInFront = .now
        guard place != frontPlace else { return }
        frontPlace = place
        showUndo()
    }
    @ObservationIgnored var peers: [WindowPlace: any WindowPeer] = [:]
    /// The project's window is gone, and its edits are being saved. Nothing more can be edited.
    public internal(set) var isLeaving = false { didSet { tabsChanged() } }
    @ObservationIgnored private var afterSheets: [() -> Void] = []
    /// Assets with unsaved edits. Asks the editors, which compare whole documents. Use it to decide something.
    public var unsaved: Set<String> { Set(editors.filter(\.value.isUnsaved).keys) }
    /// The same as the editors last said it, for menus and views, which read it often.
    public var hasUnsaved: Bool { !marked.isEmpty }
    public func hasUnsaved(_ id: String) -> Bool { marked.contains(id) }
    public var unsavedNames: [String] { marked.map(name(of:)).sorted() }
    /// Something is kept in .gametools/removed. See RemovedItems.swift.
    public internal(set) var hasRemoved = false
    private var marked: Set<String> = [] { didSet { model.unsaved = marked } }
    /// What the person chose in the question about closing the window.
    @ObservationIgnored public var closeChoice: CloseChoice?
    /// The same for windows with one asset.
    @ObservationIgnored public var closeChoices: [String: CloseChoice] = [:]
    public enum CloseChoice { case save, discard }

    @ObservationIgnored let environment: SessionEnvironment
    @ObservationIgnored let store: ProjectStore
    @ObservationIgnored let center: JobCenter
    @ObservationIgnored let gate = WriteGate()
    @ObservationIgnored private var server: OwnerServer?
    @ObservationIgnored private var watcher: ProjectWatcher?
    @ObservationIgnored private var slowCheck: Task<Void, Never>?
    @ObservationIgnored private var closed = false

    @ObservationIgnored private(set) var records: [String: Asset] = [:]
    @ObservationIgnored private var details: [String: (sha256: String, value: AssetDetails)] = [:]
    @ObservationIgnored let plays = PlayShelf()
    @ObservationIgnored private var detailTask: Task<Void, Never>?
    @ObservationIgnored private var pending: ProjectWatcher.Scope = []
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    /// How often the assets were read again. Tests use it to see that fast changes are grouped.
    @ObservationIgnored private(set) var assetRefreshes = 0

    /// Asked for and not answered yet.
    @ObservationIgnored var permissions: Set<OwnerRequest> = []
    @ObservationIgnored private var seenWaiting: Set<Int> = []
    @ObservationIgnored private var seenJobs: Set<Int> = []
    @ObservationIgnored private var notAdded: Set<Int> = []
    /// Takes finished jobs into the project, one round at a time.
    @ObservationIgnored private var adding: Task<Void, Never>?
    @ObservationIgnored private var allowedSeconds: Double = 0
    @ObservationIgnored private var lastEvent = 0
    @ObservationIgnored private var projectUndo: String?
    @ObservationIgnored private var projectUndoStep: String?
    /// The steps that live editors made, and for which asset.
    @ObservationIgnored private var liveSteps: [String: String] = [:]
    @ObservationIgnored private var projectRedo: String?

    @MainActor final class OpenEditor {
        let editor: any FileEditor
        /// The asset as the project last had it. It may be gone by now.
        var asset: Asset
        /// The file's hash when the editor last read or saved it.
        var base: String?
        /// The project has another version than the one these edits began with, or none any more.
        /// Then undo and redo in the editor can reach its own last save, which is not what the project holds.
        var diverged = false
        var isUnsaved: Bool { editor.isDirty || diverged }
        /// The save on its way.
        var saving: Task<Bool, Never>?
        /// Goes up with every edit, so that a question can tell whether the edits are still those it asked about.
        var changes = 0
        /// A version of the file the editor could not read. It isn't tried again.
        var unreadable: String?
        /// The finished products the editor was last told of: their ids, with address and hash. Nil before the first time.
        var results: [String: String]?
        var observers: [any NSObjectProtocol] = []
        init(_ editor: any FileEditor, _ asset: Asset, base: String?) { self.editor = editor; self.asset = asset; self.base = base }
    }
    @ObservationIgnored private(set) var editors: [String: OpenEditor] = [:]

    /// Finished by a job, but not on screen yet.
    @ObservationIgnored private var arrivals: [Asset] = []
    /// Last edits of closed tabs, still on their way. False when one could not be saved.
    @ObservationIgnored private var leaving: [UUID: Task<Bool, Never>] = [:]
    /// Files on their way in. False when one could not be imported.
    @ObservationIgnored private var imports: [UUID: Task<Bool, Never>] = [:]
    @ObservationIgnored private var live: [String: any LiveEditor] = [:]

    // MARK: Open and close

    public static func open(at url: URL, environment: SessionEnvironment) async throws -> ProjectSession {
        let session = ProjectSession(try await ProjectStore.open(at: url, kinds: environment.registry.assetKinds), environment)
        await session.start()
        return session
    }

    private init(_ store: ProjectStore, _ environment: SessionEnvironment) {
        self.store = store; self.environment = environment
        root = store.root
        center = JobCenter(projectRoot: store.root, workerExecutable: environment.worker)
        model.projectName = store.root.lastPathComponent
        let registry = environment.registry
        model.tools = registry.modules.map { let d = $0.descriptor; return ToolStyle(id: d.id, name: d.name, symbol: d.symbol, accent: d.accent) }
        model.ownInspector = environment.catalog.ownInspector
        model.forGames = LinkModule.kinds
        model.varying = Set(Variations.kinds)
        connectCompare()
        // A new project is made from the File menu, where a window opens for it.
        model.commands = registry.forTheWindow.map { ($0.name, tr($0.summary)) }
        model.perform = { [weak self] in self?.perform($0) }
        model.editor = { [weak self] in self?.editorView($0) }
        model.settings = { [weak self] in self?.liveEditor($0)?.settings }
        model.makers = { [weak self] asset in self.map { s in s.liveEditor(asset)?.makers.map(s.model.style) ?? [] } ?? [] }
        model.maker = { [weak self] in self?.liveEditor($0)?.maker($1.id) }
        model.mayClose = { [weak self] in self?.mayClose($0) ?? true }
        model.mayMove = { [weak self] in self?.mayMove($0) ?? false }
        model.trainingWarning = Self.trainingWarning
        model.play = { [weak self] in await self?.play($0) }
    }

    private func start() async {
        if !FileManager.default.isExecutableFile(atPath: environment.worker.path(percentEncoded: false)) {
            tell(String(localized: "Jobs can't run"), String(localized: "The gametools helper is missing from this app. Install Game Tools again."))
        }
        do {
            server = try OwnerServer(project: root, stateFolder: environment.stateFolder) { [weak self] request in
                guard let self else { return CommandAnswer(command: request.command, error: Self.isClosed) }
                return await self.run(request.command, input: request.input, caller: request.caller, dryRun: request.dryRun)
            }
        } catch {
            tell(String(localized: "The command line can't reach this window"), Self.words(error))
        }
        watcher = ProjectWatcher(root: root) { [weak self] scope in
            Task { @MainActor in self?.needsRefresh(scope) }
        }
        for step in await store.history() where !step.isUndone {
            addEvent(StepText.plain(step), command: "", caller: step.caller, time: "")
        }
        seenWaiting = Set(((try? await center.jobs()) ?? []).filter { $0.state == .waitingForApproval }.map(\.id))
        await refreshNow()
        followTabs()
        slowCheck = Task { [weak self] in
            var turn = 0
            while !Task.isCancelled {
                // Only this finds a worker that died. With no unfinished job it is just a safety net.
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { return }
                turn += 1
                if turn % 15 == 0 { self.notAdded = [] }
                guard self.runningJobs > 0 || turn % 8 == 0 else { continue }
                self.needsRefresh(.jobs)
            }
        }
    }

    /// Lets go of the project. Unsaved edits in files are lost, so ask first. Jobs keep running.
    /// False when a last edit or an import failed. Then the project stays open and says so.
    @discardableResult
    public func close() async -> Bool {
        guard !closed else { return true }
        guard await settle() else { return false }
        await variations?.close(); variations = nil   // its files go before the project does
        versions?.close(); versions = nil
        guard !closed else { return true }
        closed = true
        for editor in live.values { editor.close() }
        live = [:]
        slowCheck?.cancel(); detailTask?.cancel()
        watcher?.stop(); watcher = nil
        if let server {
            // Stopping waits for a thread, so not here on the main one.
            await Task.detached { server.stop() }.value
        }
        server = nil
        await gate.enter()   // the command that is writing finishes first
        for id in Array(editors.keys) { drop(id) }
        // Their windows close.
        model.apart = []
        await store.close()
        gate.leave()
        return true
    }

    /// Finishes what the person began: files on their way in, commands that wait for their turn, and edits that are not a step yet.
    /// False when an import or an edit failed.
    public func settle() async -> Bool {
        repeat {
            var done = true
            for task in Array(imports.values) + Array(leaving.values) where await !task.value { done = false }
            if await !flush(Set(live.keys)) { done = false }
            if !done { return false }
            // Everyone who waits at the gate now has gone through when this comes back.
            await gate.enter()
            gate.leave()
        } while !imports.isEmpty || !leaving.isEmpty || live.values.contains(where: \.isWaiting)
        return true
    }
    /// Makes waiting edits of these assets a step. Says so when one could not be saved, and returns false.
    private func flush(_ ids: Set<String>) async -> Bool {
        var saved = true
        for (id, editor) in live where ids.contains(id) && editor.isWaiting {
            if let problem = await editor.flush() { tellNotSaved(id, problem); saved = false }
        }
        return saved
    }

    /// The last edit of a closed tab. The tab comes back when it could not be saved.
    private func leave(_ id: String, _ editor: any LiveEditor) {
        let key = UUID()
        leaving[key] = Task {
            defer { leaving[key] = nil }
            guard let problem = await editor.flush() else { editor.close(); return true }
            if live[id] == nil, records[id] != nil { live[id] = editor; model.open(id) }
            tellNotSaved(id, problem)
            return false
        }
    }
    private func tellNotSaved(_ id: String, _ problem: CommandError) {
        tell(String(localized: "The last change to \(name(of: id)) was not saved"), Self.words(problem), about: id)
    }

    nonisolated static let isClosed = CommandError("project.closed", "This project is closed.", next: "Open it again.")

    // MARK: Commands

    /// Every command goes through here: from the window, the command line and agents.
    @discardableResult
    public func run(_ name: String, input: JSONValue = .object([:]), caller: Caller = .hand, dryRun: Bool = false) async -> CommandAnswer {
        let answer = await run(name, input: input, caller: caller, dryRun: dryRun, shown: Shown())
        // The command line and agents get the English that the help uses.
        return caller == .hand ? answer.inWords : answer
    }

    /// `shown`: what a question named. Nothing runs when it is different now.
    func run(_ name: String, input: JSONValue, caller: Caller, dryRun: Bool, shown: Shown) async -> CommandAnswer {
        guard !closed else { return CommandAnswer(command: name, error: Self.isClosed) }
        let registry = environment.registry
        let writes = !dryRun && registry.command(name).map { $0.effect != .read } ?? false
        // Stopping or approving a job must not wait for a long import.
        let inTurn = writes && !name.hasPrefix("job.")
        if inTurn { await gate.enter() }
        defer { if inTurn { gate.leave() } }
        guard !closed else { return CommandAnswer(command: name, error: Self.isClosed) }

        let before = inTurn ? await store.history() : []
        let context = CommandContext(caller: caller, project: store, jobs: center, dryRun: dryRun)
        var answer: CommandAnswer
        if let refusal = await refusal(name, caller, dryRun: dryRun, shown: shown) {
            answer = CommandAnswer(command: name, error: refusal)
        } else {
            answer = await registry.run(name, input: input, context: context)
        }
        guard !dryRun else { return answer }
        if caller != .hand, let error = answer.error, error.code == "approval.required" {
            do {
                try await askPermission(name, input, caller)
                answer.error = CommandError(error.code, error.message, next: "Game Tools is asking the person now. Look at the project later to see the answer.")
            } catch { answer.error = CommandError(wrapping: error) }
        }
        if writes || caller != .hand || !answer.ok {
            let after = inTurn ? await store.history() : []
            var made: String?
            if let id = answer.job { made = (try? await center.job(id))?.request.resultName }
            note(answer, caller: caller, before: before, after: after, job: made)
        }
        if writes { notAdded = []; needsRefresh(.all) }
        return answer
    }

    /// Runs a command for a click and shows what went wrong.
    @discardableResult
    func act(_ name: String, _ input: JSONValue = .object([:])) async -> Bool {
        let answer = await run(name, input: input)
        if let error = answer.error { tell(error) }
        return answer.ok
    }

    private func note(_ answer: CommandAnswer, caller: Caller, before: [ProjectStep], after: [ProjectStep], job: String?) {
        let text: String
        if let error = answer.error {
            text = tr(error.message)
        } else if let job, answer.command.hasPrefix("job.") == false {
            text = String(localized: "New job: \(job)")
        } else if let step = after.last(where: { !$0.isUndone }), !before.contains(where: { $0.id == step.id }) {
            text = StepText.plain(step)
        } else if let step = answer.result["step"]?.stringValue {
            text = step
        } else {
            text = tr(environment.registry.command(answer.command)?.summary ?? answer.command)
        }
        addEvent(text, command: answer.command, caller: caller, failed: !answer.ok)
    }

    func addEvent(_ text: String, command: String, caller: Caller, failed: Bool = false, time: String? = nil) {
        lastEvent += 1
        // 24 hours, so it fits the log's narrow column.
        let now = time ?? Date.now.formatted(Date.VerbatimFormatStyle(format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                                                                       timeZone: .current, calendar: .current))
        model.events.insert(ShellEvent(id: lastEvent, time: now, text: text, command: command, caller: caller, failed: failed), at: 0)
        if model.events.count > 500 { model.events.removeLast(model.events.count - 500) }
    }

    // MARK: Questions

    func ask(_ question: Question) { questions.append(question) }

    private func showQuestion() {
        for question in questions where !onScreen.values.contains(where: { $0.id == question.id }) {
            let place = choosePlace(for: question)
            guard onScreen[place] == nil, !betweenQuestions.contains(place) else { continue }
            onScreen[place] = question
            // Nothing waits in a window that is minimized, on another space or behind the one in front.
            if question.about != nil && place != frontPlace || peers[place]?.isSeen == false { peers[place]?.comeForward() }
        }
    }
    public enum Layer { case window, sheet }
    /// Where a window's question goes: over the app's own sheet when it has one. A studio's sheet closes first.
    public func question(at place: WindowPlace = .project, on layer: Layer) -> Question? {
        if hasSheet(place) { return layer == .sheet ? onScreen[place] : nil }
        return layer == .window && !studioSheets.contains(place) ? onScreen[place] : nil
    }
    func hasSheet(_ place: WindowPlace) -> Bool { (form != nil || log != nil || showsRebuildAll || variations != nil || versions != nil) && sheetPlace == place }
    func showSheetForRebuild() {
        sheetPlace = frontPlace
        showsRebuildAll = true
    }
    func makeVariations(_ id: String) {
        guard !isCovered, let made = VariationsSession(asset: id, session: self) else { return }
        sheetPlace = frontPlace
        variations = made
    }
    func showVersions(_ id: String) {
        guard !isCovered, let made = VersionsSession(asset: id, session: self) else { return }
        sheetPlace = frontPlace
        versions = made
    }
    /// Nothing would be lost if it closed now.
    var isIdle: Bool { unsaved.isEmpty && imports.isEmpty && leaving.isEmpty && !live.values.contains { $0.isWaiting } }
    /// A sheet or a question covers that window. What it shows must not change behind it.
    public func covers(_ place: WindowPlace) -> Bool { hasSheet(place) || onScreen[place] != nil || studioSheets.contains(place) }
    /// The same for the window in front.
    public var isCovered: Bool { covers(frontPlace) }
    /// Runs it now, or when the studio's sheet that is open has closed.
    func afterSheet(_ action: @escaping () -> Void) {
        if studioSheets.isEmpty { action() } else { afterSheets.append(action) }
    }
    func tell(_ title: String, _ message: String, about id: String? = nil) { ask(Question(title: title, message: message, about: id, choices: [Question.ok()])) }
    func tell(_ error: any Error, about id: String? = nil) {
        let e = CommandError(wrapping: error)
        tell(tr(e.message), e.next.map(tr) ?? "", about: id)
    }
    static func words(_ error: any Error) -> String {
        let e = CommandError(wrapping: error)
        return [e.message, e.next].compactMap { $0.map(tr) }.joined(separator: " ")
    }

    /// The person pressed a button of the question in front.
    public func answer(_ question: Question, _ choice: Question.Choice) {
        if let place = onScreen.first(where: { $0.value.id == question.id })?.key {
            onScreen[place] = nil
            betweenQuestions.insert(place)
            Task {
                // Long enough for the window to take the alert down.
                try? await Task.sleep(for: .milliseconds(50))
                betweenQuestions.remove(place)
                showQuestion()
            }
        }
        questions.removeAll { $0.id == question.id }
        choice.action()
    }

    // MARK: What the window asks for

    public func perform(_ action: ShellAction) {
        switch action {
        // The buttons of the project's own window.
        case .undo: undo(model.active)
        case .redo: redo(model.active)
        case .importFiles: Task { importFiles(await FilePanels.filesToImport()) }
        case .export: openExport()
        case .rebuild(let id): Task { await rebuild(id) }
        case .rebuildAll: openRebuildAll()
        case .makeVariations(let id): makeVariations(id)
        case .showVersions(let id): showVersions(id)
        case .remove(let id): remove(id)
        case .acceptChange(let id): reloadFromDisk(id)
        case .rename(let id): openForm("asset.rename", preset: ["asset": .string(id), "name": .string(name(of: id))])
        case .allowLink(let id): allowLink(id)
        case .showInFinder(let id): if let record = records[id] { FilePanels.showInFinder([record.isLinked ? URL(filePath: record.path) : store.url(of: record)]) }
        case .approve(let job): Task { await act("job.approve", ["job": .int(job)]) }
        case .allowSession(let job): Task { await allowSession(job) }
        case .cancelJob(let job): Task { await act("job.cancel", ["job": .int(job)]) }
        case .resumeJob(let job): resume(job)
        case .sendToGame(let id): Task { await sendToGame(id) }
        case .showLog(let job): showLog(job)
        case .run(let name): runByName(name)
        }
    }

    private func runByName(_ name: String) {
        switch name {
        case "project.undo": undo()
        case "project.redo": redo()
        default: openForm(name)
        }
    }

    /// Opens the generated form. The asset in front is filled in where it fits. An open form stays, with what was typed.
    public func openForm(_ name: String, preset: [String: JSONValue] = [:]) {
        // It may be over another window.
        guard form == nil else { peers[sheetPlace]?.comeForward(); return }
        guard let command = environment.registry.command(name) else { return }
        if log == nil { sheetPlace = frontPlace }
        form = CommandFormModel(command: command, session: self, preset: preset, defaults: FormDefaults(store: environment.defaults).values(for: command))
    }

    /// Files dropped on the window or chosen in the panel. A tool's own file is copied in, a picture becomes a material.
    /// The task gives false when one could not be imported.
    @discardableResult public func importFiles(_ files: [URL]) -> Task<Bool, Never>? {
        guard !files.isEmpty else { return nil }
        let key = UUID()
        let work = Task {
            defer { imports[key] = nil }
            var all = true
            for file in files {
                let (command, input) = Self.importCommand(for: file, registry: environment.registry)
                if await !act(command, input) { all = false }
            }
            return all
        }
        imports[key] = work
        return work
    }

    static func importCommand(for file: URL, registry: CommandRegistry) -> (String, JSONValue) {
        let path = JSONValue.string(file.path(percentEncoded: false))
        let known = registry.assetKinds.contains { $0.fileExtension.lowercased() == file.pathExtension.lowercased() }
        if !known, FilePanels.isPicture(file), registry.command("material.import") != nil { return ("material.import", ["picture": path]) }
        return ("asset.import", ["file": path])
    }

    /// Makes the asset again in its place, as one step that can be undone. A training waits for approval first, as always.
    func rebuild(_ id: String) async {
        do {
            guard try await saveBeforeRebuild(id) else { return }
            let answer = await run("asset.rebuild", input: ["asset": .string(id)])
            if let error = answer.error { throw error }
            if answer.job != nil { model.showJobs() }
        } catch let error as CommandError where error.code.hasPrefix("rebuild.") {
            tell(String(localized: "This can't be rebuilt"), Self.words(error))
        } catch { tell(error) }
    }

    /// A command that a person starts reads the files, so edits that it would miss are saved first. False when that failed, and then a question says why.
    func saveEdits(for command: Command, _ input: JSONValue) async -> Bool {
        // These are about the project's list and not about what a file holds. Edits must not be saved over a version that is about to be taken.
        // Keeping a version and going back to one are about what the file holds.
        let isVersion = ["asset.keep", "asset.restore"].contains(command.name)
        guard isVersion || !command.name.hasPrefix("asset.") && !command.name.hasPrefix("job.") else { return true }
        let named = command.input.fields.filter { $0.kind == .asset }.compactMap { input[$0.name]?.stringValue }
            + (input["assets"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        // An export without a list takes everything.
        let ids = Set(records.values.filter { command.name == "project.export" && input["assets"] == nil || named.contains($0.id) || named.contains($0.name) }.map(\.id))
        guard await flush(ids) else { return false }
        for id in ids.sorted() where await !save(id) { return false }
        return true
    }

    /// The result's name. Only names of its own kind are taken, so a bake is called like its room.
    private func resultName(for id: String, kind: String) -> String {
        Self.freeName(records[id]?.name ?? "", taken: records.values.filter { $0.kind == kind }.map(\.name)
            + model.jobs.filter { !$0.state.isFinished && $0.request.resultKind == kind }.map(\.request.resultName))
    }

    static func freeName(_ name: String, taken: [String]) -> String {
        let used = Set(taken.map { $0.lowercased() })
        guard used.contains(name.lowercased()) else { return name }
        // "Brick 2" becomes "Brick 3", not "Brick 2 2".
        var stem = name
        if let space = name.lastIndex(of: " "), Int(name[name.index(after: space)...]) != nil { stem = String(name[..<space]) }
        var number = 2
        while used.contains("\(stem) \(number)".lowercased()) { number += 1 }
        return "\(stem) \(number)"
    }

    /// `act` removes it from the project and returns false when that failed. Then the edits stay too.
    func remove(_ id: String, by act: (() async -> Bool)? = nil) {
        let act = act ?? { [weak self] in await self?.act("asset.remove", ["asset": .string(id)]) ?? false }
        guard unsaved.contains(id) else { Task { _ = await act() }; return }
        ask(Question(title: String(localized: "Remove \(name(of: id))?"), message: String(localized: "It has unsaved edits, which will be lost."), about: id, choices: [
            .init("remove", String(localized: "Remove"), .destructive) { [weak self] in
                Task {
                    guard let self else { return }
                    // Its asset may be gone already, and only the edits are left.
                    let removed = self.records[id] == nil ? true : await act()
                    if removed { self.discard(id); self.model.close(id) }
                }
            },
            Question.cancel(),
        ]))
    }

    /// A link that came with the project can lead to any file of this person, so the question shows the whole path.
    private func allowLink(_ id: String) {
        guard let record = records[id], record.isLinked else { return }
        ask(Question(title: String(localized: "Let the project read this file?"),
                     message: record.path + "\n\n" + String(localized: "It is outside the project folder. Allow it only if you know the file and trust where the project comes from.")
                        + "\n" + String(localized: "Once allowed, this project may read this file on this Mac at any time, for agents too."), choices: [
            .init("allow", String(localized: "Allow")) { [weak self] in Task { await self?.act("asset.allow", ["asset": .string(id), "file": .string(record.path)]) } },
            Question.cancel(),
        ]))
    }

    private func showLog(_ id: Int) {
        guard let job = model.jobs.first(where: { $0.id == id }) else { return }
        if form == nil { sheetPlace = frontPlace }
        log = JobLog(job: job, file: root.appending(path: job.log))
    }

    /// Opens the form for a new job that goes on from a stopped one, with the same time limit. The person starts it there.
    private func resume(_ id: Int) {
        guard let request = model.jobs.first(where: { $0.id == id })?.request, let command = environment.registry.command(request.command) else { return }
        var input: [String: JSONValue] = ["resume": .int(id)]
        for source in request.sources where command.input.fields.contains(where: { $0.name == source.role }) { input[source.role] = .string(source.asset) }
        let minutes = request.timeLimit / 60
        if command.input.fields.contains(where: { $0.name == "minutes" }) { input["minutes"] = Int(exactly: minutes).map(JSONValue.int) ?? .number(minutes) }
        openForm(command.name, preset: input)
    }

    private func allowSession(_ id: Int) async {
        guard let job = model.jobs.first(where: { $0.id == id }) else { return }
        // Allowing a short run later must not take back a longer one.
        allowedSeconds = max(allowedSeconds, job.request.timeLimit)
        await center.allowGPURuns(upTo: allowedSeconds)
        await act("job.approve", ["job": .int(id)])
    }

    /// Saves the edits first. Then it runs at once, except for a new terrain, which changes play.
    private func sendToGame(_ id: String) async {
        guard await save(id), let asset = records[id] else { return }
        guard asset.kind == "terrain" else { return await send(id) }
        ask(Question(title: String(localized: "Send \(asset.name) to the game?"),
                     message: String(localized: "A new terrain changes play, and not only looks. Plants and rocks alone don't."), about: id, choices: [
            .init("terrain", String(localized: "Send Terrain")) { [weak self] in Task { await self?.send(id, ["changesPlay": true]) } },
            .init("scatter", String(localized: "Only Plants and Rocks")) { [weak self] in Task { await self?.send(id, ["format": "terrain_scatter"]) } },
            Question.cancel(),
        ]))
    }

    private func send(_ id: String, _ more: [String: JSONValue] = [:]) async {
        let input = more.merging(["asset": .string(id)]) { $1 }, name = name(of: id)
        // Games know assets by plain names. When this one has a space, the person sees and confirms the other name.
        let plain = String(name.unicodeScalars.map { $0.isASCII && ($0.properties.isAlphabetic || "0"..."9" ~= $0 || "-_".unicodeScalars.contains($0)) ? Character($0) : "-" }.prefix(64))
        guard plain == name else { return openForm("link.send", preset: input.merging(["id": .string(plain)]) { $1 }) }
        let answer = await run("link.send", input: .object(input))
        if let error = answer.error { return tell(error, about: id) }
        // Such as that no game is listening yet.
        if !answer.warnings.isEmpty { tell(String(localized: "\(name) was sent"), answer.warnings.map(tr).joined(separator: "\n"), about: id) }
    }

    // MARK: Undo

    private var front: OpenEditor? { frontID.flatMap { editors[$0] } }

    /// The editor in front first, then the project log. Nothing while a form or a question covers them.
    /// `typing`: a text field has the cursor. Then only what the editor in front did, because another step of the project
    /// has nothing to do with that field.
    public func undo(typing: Bool = false) { undo(frontID, typing: typing) }
    public func redo(typing: Bool = false) { redo(frontID, typing: typing) }

    private func undo(_ id: String?, typing: Bool = false) {
        guard !isAsked(id) else { return }
        if let manager = id.flatMap({ editors[$0] })?.editor.undoManager, manager.canUndo { manager.undo(); return showUndo() }
        let waiting = id.flatMap { live[$0] }.flatMap { $0.isWaiting ? $0 : nil }
        let isOwn = projectUndoStep.flatMap { liveSteps[$0] }.map { $0 == id } ?? false
        guard waiting != nil || projectUndo != nil && (!typing || isOwn), !isAsked() else { return }
        // An edit that is not a step yet becomes one first, so this undoes it and not the step before.
        // When that fails, its editor says why, and nothing else is undone.
        Task { if await waiting?.flush() == nil { await act("project.undo") } }
    }
    private func redo(_ id: String?, typing: Bool = false) {
        guard !isAsked(id) else { return }
        if let manager = id.flatMap({ editors[$0] })?.editor.undoManager, manager.canRedo { manager.redo(); return showUndo() }
        guard projectRedo != nil, !typing, !isAsked() else { return }
        Task { await act("project.redo") }
    }
    /// A form, a log or a question is over the asset's window.
    private func isAsked(_ id: String?) -> Bool {
        let place = id.map(place(of:)) ?? .project
        return hasSheet(place) || onScreen[place] != nil
    }
    /// Over any window. A step of the project may change what they are about.
    private func isAsked() -> Bool { form != nil || log != nil || showsRebuildAll || variations != nil || versions != nil || !onScreen.isEmpty }

    /// For the menu, which acts on the window in front. The project window's buttons have their own names in the model.
    public private(set) var frontUndo: String?
    public private(set) var frontRedo: String?

    private func showUndo() {
        func name(_ can: Bool?, _ action: String?) -> String? {
            guard can == true else { return nil }
            return action.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Edit")
        }
        func names(_ id: String?) -> (undo: String?, redo: String?) {
            let manager = id.flatMap { editors[$0] }?.editor.undoManager
            return (name(manager?.canUndo, manager?.undoActionName) ?? projectUndo, name(manager?.canRedo, manager?.redoActionName) ?? projectRedo)
        }
        let window = names(model.active), front = names(frontID)
        if model.undoName != window.undo { model.undoName = window.undo }
        if model.redoName != window.redo { model.redoName = window.redo }
        if frontUndo != front.undo { frontUndo = front.undo }
        if frontRedo != front.redo { frontRedo = front.redo }
    }

    // MARK: Reading the project

    func needsRefresh(_ scope: ProjectWatcher.Scope) {
        guard !closed else { return }
        pending.formUnion(scope)
        guard refreshTask == nil else { return }
        refreshTask = Task {
            while !pending.isEmpty, !closed {
                let scope = pending
                pending = []
                if scope.contains(.jobs) { await refreshJobs() }
                if scope.contains(.assets) { await refreshAssets() }
            }
            refreshTask = nil
        }
    }

    /// Reads everything and waits for it.
    public func refreshNow() async {
        needsRefresh(.all)
        await refreshTask?.value
    }

    private func refreshAssets() async {
        assetRefreshes += 1
        let seen = await look()
        if !closed { take(seen) }
    }

    /// What reading the project gave, and what the editors held when it began.
    struct Seen {
        var assets: [(asset: Asset, state: AssetState)] = []
        var steps: [ProjectStep] = []
        var hasRemoved = false
        var notices: [String] = []
        let bases: [String: String?]
    }
    func look() async -> Seen {
        var seen = Seen(bases: editors.mapValues(\.base))
        for asset in await store.assets() {
            // A link that nobody allowed can't be read. The row says so with `link`.
            seen.assets.append((asset, store.isAllowed(asset) ? (try? await store.state(of: asset)) ?? .missing : .missing))
        }
        seen.steps = await store.history()
        seen.hasRemoved = await store.hasRemovedItems()
        seen.notices = await store.takeNotices()
        return seen
    }
    func take(_ seen: Seen) {
        if hasRemoved != seen.hasRemoved { hasRemoved = seen.hasRemoved }
        for notice in seen.notices { tellNotice(notice) }
        records = Dictionary(seen.assets.map { ($0.asset.id, $0.asset) }, uniquingKeysWith: { first, _ in first })
        let last = seen.steps.last { !$0.isUndone }
        projectUndo = last.map(StepText.menu)
        projectUndoStep = last?.id
        projectRedo = seen.steps.first { $0.isUndone }.map(StepText.menu)
        // An editor that was opened, saved or reloaded meanwhile is ahead of what was read. The next round is on its way.
        let ahead = Set(editors.filter { seen.bases[$0.key] != .some($0.value.base) }.keys)
        followVersions(but: ahead)
        var rows = seen.assets.map { asset, state in
            let known = details[asset.id]?.value
            return ShellAsset(id: asset.id, name: asset.name, kind: asset.kind, tool: asset.tool, state: isBehind(asset) ? .changedOutside : state,
                              facts: known.map { AssetFacts.rows($0.facts) } ?? [], sources: asset.origin?.sources.map(\.asset) ?? [],
                              origin: asset.origin.map { origin in
                                  AssetFacts.origin(origin, command: environment.registry.command(origin.command)) { records[$0]?.name }
                              },
                              link: asset.isLinked ? .init(path: asset.path, isAllowed: store.isAllowed(asset)) : nil,
                              caption: known.flatMap { AssetFacts.caption($0.facts) }, picture: known?.picture)
        }
        // An asset removed while its editor has edits keeps its tab, so the edits can still be saved as a copy.
        for (id, open) in editors.sorted(by: { $0.key < $1.key }) where records[id] == nil && (open.isUnsaved || isHeld(id)) {
            rows.append(ShellAsset(id: id, name: open.asset.name, kind: open.asset.kind, tool: open.asset.tool, state: .missing, picture: details[id]?.value.picture))
        }
        if model.assets != rows { model.assets = rows }
        syncEditors(rows, but: ahead)
        updateLive()
        showUndo()
        loadDetails()
    }

    /// The editor in front has a sheet open. A reload makes a new document and would throw away what was typed there, so it waits.
    private func isHeld(_ id: String) -> Bool { studioSheets.contains(place(of: id)) && shows(id) }
    /// It is on screen: in front of the project's window, or in its own.
    private func shows(_ id: String) -> Bool { model.active == id || model.apart.contains(id) }
    /// Held, and the project has another version by now.
    private func isBehind(_ asset: Asset) -> Bool {
        guard isHeld(asset.id), let open = editors[asset.id] else { return false }
        return open.saving == nil && !open.isUnsaved && open.base != asset.sha256
    }

    /// Marks the editors whose edits belong to another version than the project's.
    private func followVersions(but ahead: Set<String>) {
        for (id, open) in editors where open.saving == nil && !ahead.contains(id) {
            if let record = records[id] { open.asset = record }
            guard open.isUnsaved else { continue }
            open.diverged = records[id].map { $0.sha256 != open.base } ?? true
            edited(id)
        }
    }

    /// An editor without edits follows the project: after an undo, an agent's change or an accepted outside change.
    private func syncEditors(_ rows: [ShellAsset], but ahead: Set<String>) {
        for (id, open) in editors where open.saving == nil && !open.isUnsaved && !ahead.contains(id) && !isHeld(id) {
            guard let row = rows.first(where: { $0.id == id }) else { drop(id); continue }
            if row.state == .current || row.state == .outOfDate, open.base != records[id]?.sha256,
               open.unreadable == nil || open.unreadable != records[id]?.sha256 { reload(id, open) }
        }
        for id in model.tabs + model.apart where !rows.contains(where: { $0.id == id }) && !unsaved.contains(id) { model.close(id) }
        if let id = model.active, !rows.contains(where: { $0.id == id }) { model.active = nil }
        for id in editors.keys where !isHeld(id) { giveResults(to: id) }
    }

    /// Tells an editor of the finished products in the project, such as light bakes.
    private func giveResults(to id: String) {
        guard let open = editors[id], let product = open.editor.product else { return }
        let made = records.values.filter { $0.kind == product.kind }.sorted { $0.id < $1.id }
        let before = open.results
        let results = Dictionary(uniqueKeysWithValues: made.map { ($0.id, store.url(of: $0).path(percentEncoded: false) + " " + $0.sha256) })
        guard results != before else { return }
        open.results = results
        open.editor.results = made.map { store.url(of: $0) }
        guard let before else { return }   // The editor was just opened, so nothing here is new.
        for asset in made where before[asset.id] == nil && asset.origin?.sources.contains(where: { $0.asset == id }) == true {
            do { try open.editor.finished(store.url(of: asset)) } catch {
                addEvent(Self.words(error), command: product.command, caller: .hand, failed: true)
            }
        }
    }

    /// An editor's own button for a new product. The job reads the file, so the edits are saved first.
    private func askToMake(_ id: String, _ product: EditorProduct) {
        guard let name = records[id]?.name, let command = environment.registry.command(product.command) else { return }
        if product.hasForm {
            Task {
                guard await save(id), form == nil else { return }
                openForm(product.command, preset: [product.field: .string(id), "name": .string(resultName(for: id, kind: product.kind))])
            }
            return
        }
        let title = String(localized: "Start a run for \(name)?")
        guard !questions.contains(where: { $0.title == title }) else { return }   // pressed twice
        let note = String(localized: "Your edits are saved first. The result joins the project when it is done.")
        // The question comes at once, so this looks here. It takes about 10 ms.
        let training = command.effect == .job(.gpu) ? OtherTraining.warning().map(tr) : nil
        ask(Question(title: title, message: [tr(command.summary), note, training].compactMap(\.self).joined(separator: "\n\n"), choices: [
            .init("start", String(localized: "Start")) { [weak self] in
                Task {
                    guard let self, await self.save(id) else { return }
                    if await self.act(product.command, [product.field: .string(id), "name": .string(self.resultName(for: id, kind: product.kind))]) { self.model.showJobs() }
                }
            },
            Question.cancel(),
        ]))
    }

    /// Facts and pictures, one asset at a time, off the main thread.
    private func loadDetails() {
        guard detailTask == nil else { return }
        detailTask = Task {
            defer { detailTask = nil }
            var isNew = false
            while !Task.isCancelled, !closed {
                let next = model.assets.first { row in
                    guard row.state == .current || row.state == .outOfDate, let record = records[row.id] else { return false }
                    return details[row.id]?.sha256 != record.sha256
                }
                guard let id = next?.id, let record = records[id] else {
                    if isNew { await ProjectCover.save(model.assets.compactMap(\.picture), in: root) }
                    return
                }
                isNew = true
                var read = AssetDetails(facts: .null)
                if let kind = environment.registry.assetKinds.first(where: { $0.id == record.kind }) {
                    let url = store.url(of: record)
                    read = await Task.detached(priority: .utility) { AssetDetails.read(url, kind: kind) }.value
                }
                guard !closed else { return }
                details[id] = (record.sha256, read)
                if let i = model.assets.firstIndex(where: { $0.id == id }) {
                    model.assets[i].facts = AssetFacts.rows(read.facts)
                    model.assets[i].caption = AssetFacts.caption(read.facts)
                    model.assets[i].picture = read.picture
                }
            }
        }
    }

    /// The pictures for a card the pointer rests on. They are kept until the asset changes.
    private func play(_ row: ShellAsset) async -> CardPlay? {
        guard !closed, row.state == .current || row.state == .outOfDate, let record = records[row.id], store.isAllowed(record) else { return nil }
        let facts = details[row.id].flatMap { $0.sha256 == record.sha256 ? $0.value.facts : nil } ?? .null
        return await plays.play(record, facts: facts, registry: environment.registry, context: CommandContext(caller: .hand, project: store, jobs: center))
    }

    // MARK: Jobs

    private func refreshJobs() async {
        guard var jobs = try? await center.jobs() else { return }
        if adding == nil, jobs.contains(where: { $0.state == .done && $0.asset == nil && !notAdded.contains($0.id) }) {
            if gate.isBusy {
                // A long export must not stop the list and the approvals. The results join after it.
                adding = Task {
                    await addFinished()
                    adding = nil
                    needsRefresh(.jobs)
                }
            } else {
                await addFinished()
                jobs = (try? await center.jobs()) ?? jobs
            }
        }
        guard !closed else { return }
        jobs.sort { $0.id > $1.id }
        for i in jobs.indices { jobs[i].error = jobs[i].error?.inWords }
        for job in jobs where job.state == .waitingForApproval && seenWaiting.insert(job.id).inserted && job.request.caller != .hand {
            // Someone who asked by hand is already in this window, and Jobs opens there.
            environment.tellWaiting(job, model.projectName)
        }
        if jobs.contains(where: { !seenJobs.contains($0.id) }) {
            seenJobs.formUnion(jobs.map(\.id))
            model.showJobs()
        }
        if model.jobs != jobs {
            model.jobs = jobs
            // With a new asset, the assets are read next and the editors hear of both together.
            if arrivals.isEmpty { updateLive() }
        }
    }

    /// Makes the results of finished jobs assets of the project.
    private func addFinished() async {
        await gate.enter()
        defer { gate.leave() }
        guard !closed else { return }
        do {
            let added = try await center.settle(into: store)
            arrivals += added
            let done = (try? await center.jobs()) ?? []
            for asset in added {
                // The one who asked for the job.
                let caller = done.first { $0.asset == asset.id }?.request.caller ?? .hand
                addEvent(String(localized: "Finished \(asset.name)"), command: asset.origin?.command ?? "", caller: caller)
            }
        } catch {
            addEvent(Self.words(error), command: "", caller: .hand, failed: true)
        }
        needsRefresh(.assets)
        // Don't try the same ones again until something changes.
        if let jobs = try? await center.jobs() { notAdded = Set(jobs.filter { $0.state == .done && $0.asset == nil }.map(\.id)) }
    }

    /// Jobs that go on after the app quits.
    public var runningJobs: Int { model.jobs.count { [.queued, .running, .stopping, .paused].contains($0.state) } }

    // MARK: Editors

    private func editorView(_ asset: ShellAsset) -> AnyView? {
        switch environment.catalog.entries[asset.kind] {
        case .view(let make): return make(asset, self)
        case .live: return liveEditor(asset)?.view
        case .file:
            if let open = editors[asset.id] { return open.editor.view }
            guard asset.state != .missing else { return nil }
            do { return try openEditor(asset.id)?.editor.view } catch {
                return AnyView(ContentUnavailableView(String(localized: "\(asset.name) can't be opened"), systemImage: "exclamationmark.triangle",
                                                      description: Text(verbatim: Self.words(error))))
            }
        case nil: return nil
        }
    }

    /// One for each open asset, made on first use.
    private func liveEditor(_ asset: ShellAsset) -> (any LiveEditor)? {
        if let editor = live[asset.id] { return editor }
        guard !closed, case .live(let make)? = environment.catalog.entries[asset.kind], asset.state != .missing, let context = context(of: asset.id) else { return nil }
        let editor = make(context)
        live[asset.id] = editor
        return editor
    }

    /// What a live editor knows: the asset, the files it is linked to, and the jobs.
    func context(of id: String) -> EditorContext? {
        guard let record = records[id] else { return nil }
        var sources: [String: URL] = [:]
        for source in record.origin?.sources ?? [] { sources[source.role] = records[source.asset].map { store.url(of: $0) } }
        // For a material, the newest texture made from it.
        let made = records.values.filter { $0.kind == "ntex" && $0.origin?.sources.contains { $0.asset == id } == true }
        let newest = model.jobs.lazy.compactMap(\.asset).first { done in made.contains { $0.id == done } }
        if let texture = made.first(where: { $0.id == newest }) ?? made.min(by: { $0.id < $1.id }) { sources["texture"] = store.url(of: texture) }
        return EditorContext(asset: record, url: store.url(of: record), sources: sources, jobs: model.jobs,
                             run: { [weak self] name, input in await self?.run(name, input: input, for: id) ?? CommandAnswer(command: name, error: Self.isClosed.inWords) },
                             open: { [weak self] in self?.model.open($0) }, trainingWarning: model.trainingWarning)
    }
    /// A command of a live editor. Undo asks later whose step it was.
    private func run(_ name: String, input: JSONValue, for id: String) async -> CommandAnswer {
        let answer = await run(name, input: input)
        if answer.ok, environment.registry.command(name)?.effect == .write, let step = await store.history().last(where: { !$0.isUndone }) { liveSteps[step.id] = id }
        return answer
    }
    private func updateLive() {
        for (id, editor) in live { if let context = context(of: id) { editor.update(context) } else { live[id] = nil; editor.close() } }
        // A finished job's asset replaces the view that made it.
        for made in arrivals {
            arrivals.removeAll { $0.id == made.id }
            guard let source = made.origin?.sources.first(where: { model.making[$0.asset] == made.tool })?.asset else { continue }
            // Not while that view has a sheet open: it would go with its view.
            afterSheet { [weak self] in
                guard let self else { return }
                model.making[source] = nil
                guard model.asset(made.id) != nil else { return }
                if model.active == source { model.open(made.id) }
                // Its own window goes back to the asset. The new one waits in a tab.
                if model.apart.contains(source), !model.apart.contains(made.id), !model.tabs.contains(made.id) { model.tabs.append(made.id) }
            }
        }
    }

    /// The editor of a file asset, made on first use.
    @discardableResult
    func openEditor(_ id: String) throws -> OpenEditor? {
        if let open = editors[id] { return open }
        guard !closed, let record = records[id], case .file(let make)? = environment.catalog.entries[record.kind] else { return nil }
        let url = store.url(of: record)
        let (editor, base) = try steady(record) { try make(url) }
        let open = OpenEditor(editor, record, base: base)
        editor.isActive = shows(id) && !isLeaving
        editor.onChange = { [weak self, weak open] in open?.changes += 1; self?.edited(id) }
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange, .NSUndoManagerDidCloseUndoGroup] {
            open.observers.append(NotificationCenter.default.addObserver(forName: name, object: editor.undoManager, queue: .main) { [weak self] _ in
                // Later, because the manager is still in the middle of its change.
                Task { @MainActor in self?.editors[id]?.changes += 1; self?.edited(id) }
            })
        }
        editors[id] = open
        if let product = editor.product { editor.onMake = { [weak self] in self?.askToMake(id, product) } }
        connectStudio(editor, for: id)
        giveResults(to: id)
        return open
    }

    /// Runs `read` and returns the hash of what it read, or no hash when the file changed meanwhile.
    private func steady<T>(_ record: Asset, _ read: () throws -> T) throws -> (T, String?) {
        // Already compared with its record, away from the main thread. A change since then gives the asset a new hash or
        // another state, and both are noticed as for any open editor.
        if let state = model.asset(record.id)?.state, state == .current || state == .outOfDate { return (try read(), record.sha256) }
        let url = store.url(of: record), before = try? FileHash.sha256(of: url)
        let value = try read()
        return (value, before == (try? FileHash.sha256(of: url)) ? before : nil)
    }

    private func edited(_ id: String) {
        guard let open = editors[id] else { return }
        if open.isUnsaved { if !marked.contains(id) { marked.insert(id) } } else if marked.contains(id) { marked.remove(id) }
        showUndo()
    }

    private func reload(_ id: String, _ open: OpenEditor) {
        guard let record = records[id] else { return }
        let url = store.url(of: record)
        do {
            (_, open.base) = try steady(record) { try open.editor.reload(from: url) }
            open.diverged = false
        } catch {
            open.unreadable = record.sha256
            tell(error)
        }
        edited(id)
    }

    private func drop(_ id: String) {
        guard let open = editors.removeValue(forKey: id) else { return }
        open.observers.forEach(NotificationCenter.default.removeObserver)
        open.editor.close()
        marked.remove(id)
        // The row that kept its tab.
        if records[id] == nil { model.assets.removeAll { $0.id == id } }
        showUndo()
    }

    /// Throws away unsaved edits.
    public func discard(_ id: String) { drop(id) }
    public func discardAll() { for id in unsaved { drop(id) } }

    /// Keeps `isActive` right, and forgets editors whose tab is gone.
    private func followTabs() {
        withObservationTracking {
            _ = (model.active, model.tabs, model.apart)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.closed else { return }
                self.tabsChanged()
                self.followTabs()
            }
        }
    }
    private func tabsChanged() {
        for (id, open) in editors {
            open.editor.isActive = shows(id) && !isLeaving
            if !model.tabs.contains(id), !model.apart.contains(id), !open.isUnsaved { drop(id) }
        }
        for (id, editor) in live where !model.tabs.contains(id) && !model.apart.contains(id) {
            live[id] = nil
            if editor.isWaiting { leave(id, editor) } else { editor.close() }
        }
        forgetWindows()
        showUndo()
    }

    /// A window that is gone keeps no question, form or front place.
    private func forgetWindows() {
        func isGone(_ place: WindowPlace) -> Bool { if case .asset(let id) = place { !model.apart.contains(id) } else { false } }
        if isGone(frontPlace) { frontPlace = .project }
        if isGone(sheetPlace) { sheetPlace = .project }
        for place in studioSheets where isGone(place) { setStudioSheet(false, on: place) }
        let left = onScreen.keys.filter(isGone)
        for place in left { onScreen[place] = nil }
        if !left.isEmpty { showQuestion() }
    }

    private func mayClose(_ id: String) -> Bool {
        guard let open = editors[id], open.isUnsaved else { return true }
        ask(Question(title: String(localized: "Save the changes to \(name(of: id))?"), message: String(localized: "Your edits are lost if you don't save them."), about: id, choices: [
            .init("save", String(localized: "Save")) { [weak self] in Task { if await self?.save(id) == true { self?.model.close(id) } } },
            .init("discard", String(localized: "Don't Save"), .destructive) { [weak self] in self?.discard(id); self?.model.close(id) },
            Question.cancel(),
        ]))
        return false
    }

    // MARK: Saving

    public var canSave: Bool { frontID.map(marked.contains) ?? false }
    public func saveFront() { if let id = frontID { Task { await save(id) } } }

    /// Tries every file, also after one failed.
    @discardableResult
    public func saveAll() async -> Bool {
        var all = true
        for id in unsaved.sorted() where await !save(id) { all = false }
        return all
    }

    /// Saves one editor as one step in the project. False when it could not, and then the edits are still there.
    @discardableResult
    public func save(_ id: String) async -> Bool { await save(id, over: nil) }

    /// `over` is the content the person agreed to replace.
    private func save(_ id: String, over agreed: String?) async -> Bool {
        // A save on its way comes first. Then this one has only what was edited since.
        while let earlier = editors[id]?.saving { guard await earlier.value else { return false } }
        guard let open = editors[id], open.isUnsaved else { return true }
        guard !closed else { return false }
        let task = Task {
            defer { open.saving = nil }
            return await write(id, open, over: agreed)
        }
        open.saving = task
        return await task.value
    }

    private func write(_ id: String, _ open: OpenEditor, over agreed: String?) async -> Bool {
        await gate.enter()
        defer { gate.leave() }
        // Its edits may be thrown away while this waits or writes. Then there is nothing to save any more.
        var isGone: Bool { editors[id] !== open }
        guard !isGone else { return true }
        do {
            let snapshot = try open.editor.snapshot()
            let asset = try await store.asset(id)
            guard asset.sha256 == open.base || asset.sha256 == agreed else { askAboutConflict(asset); return false }
            let folder = try await store.stagingFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let staged = folder.appending(path: store.url(of: asset).lastPathComponent)
            try await Task.detached { try snapshot.write(to: staged) }.value
            guard !isGone else { return true }
            // This refuses when another program changed the file.
            let saved = try await store.replace(id, staged: staged, origin: asset.origin, caller: .hand)
            // From here on it is saved, whatever the editor says.
            open.base = saved.sha256
            open.diverged = false
            if !isGone { try? open.editor.markSaved(snapshot, at: store.url(of: saved)) }
            addEvent(String(localized: "Saved \(saved.name)"), command: "", caller: .hand)
            edited(id)
            needsRefresh(.assets)
            return true
        } catch {
            needsRefresh(.assets)
            guard !isGone else { return true }
            let words = switch (error as? CommandError)?.code {
            case "asset.changedOutside":
                String(localized: "Another app changed this file. Nothing was overwritten, and your edits are still here. Press Reload to use the other app's version.")
            case "asset.notFound": String(localized: "It is not in the project any more. Your edits are still here.")
            default: Self.words(error)
            }
            tellRefused(id, words)
            return false
        }
    }

    private func askAboutConflict(_ asset: Asset) {
        let current = asset.sha256, id = asset.id
        ask(Question(title: String(localized: "\(asset.name) changed in the project"),
                     message: String(localized: "This happened after you started editing. If you save yours, Undo can bring the project's version back. If you use the project's, your edits are lost."), about: id, choices: [
            .init("replace", String(localized: "Save Mine")) { [weak self] in Task { await self?.save(id, over: current) } },
            .init("copy", String(localized: "Save a Copy…")) { [weak self] in
                Task {
                    guard let self else { return }
                    await self.saveCopy(id)
                    // The copy decides nothing about the project, so the question stays.
                    if self.editors[id]?.isUnsaved == true, let now = try? await self.store.asset(id) { self.askAboutConflict(now) }
                }
            },
            .init("reload", String(localized: "Use the Project's"), .destructive) { [weak self] in
                guard let self, let open = self.editors[id] else { return }
                self.reload(id, open)
            },
            Question.cancel(),
        ]))
    }

    /// The Reload button: takes the other program's version into the project.
    private func reloadFromDisk(_ id: String) {
        askToReload(id) { [weak self] in
            Task {
                guard let self else { return }
                let agreed = self.editors[id]?.changes
                guard await self.act("asset.accept", ["asset": .string(id)]) else { return }
                await self.refreshNow()
                guard let open = self.editors[id], open.isUnsaved else { return }
                // What was edited while this waited, nobody has agreed to lose.
                if open.changes == agreed { self.reload(id, open) } else { self.askToReload(id) { [weak self] in self?.editors[id].map { self?.reload(id, $0) } } }
            }
        }
    }
    private func askToReload(_ id: String, _ reload: @escaping () -> Void) {
        guard unsaved.contains(id) else { return reload() }
        ask(Question(title: String(localized: "Reload \(records[id]?.name ?? "")?"), message: String(localized: "Your unsaved edits are replaced by the other app's version."), about: id, choices: [
            .init("reload", String(localized: "Reload"), .destructive, action: reload),
            Question.cancel(),
        ]))
    }

    // MARK: For the menus and forms

    public func name(of id: String) -> String { records[id]?.name ?? editors[id]?.asset.name ?? id }
    public var frontPanes: [String] { front?.editor.panes ?? [] }
    public func showPane(_ index: Int) { front?.editor.pane = index }
    /// Command-W. Not while something covers the window.
    public func closeFront() { if !isCovered, let id = frontID { model.close(id) } }
    public func url(ofAsset id: String) -> URL? { records[id].map { store.url(of: $0) } }
}

/// The log of one job, for the sheet.
public struct JobLog: Identifiable {
    public let job: JobStatus
    public let file: URL
    public var id: Int { job.id }

    /// The end of the log. A long one is not read whole.
    static func tail(_ file: URL, bytes: UInt64 = 200_000) -> String {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: end > bytes ? end - bytes : 0)
        return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
    }
}
