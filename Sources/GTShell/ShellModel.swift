import CoreGraphics
import GTCore
import Observation
import SwiftUI

public struct ShellAsset: Identifiable, Hashable {
    public let id: String
    public var name, kind, tool: String
    public var state: AssetState
    public var facts: [Fact]
    public var sources: [String]       // asset ids it was made from
    public var origin: Origin?
    /// Set for a file that stays outside the project.
    public var link: Link?
    /// The one fact that tells most, for the card. Without it, the card names the tool.
    public var caption: String?
    public var picture: CGImage?
    public struct Fact: Hashable {
        public let label, value: String
        public init(_ label: String, _ value: String) { self.label = label; self.value = value }
    }
    /// How it was made, in words for people.
    public struct Origin: Hashable {
        /// The command, and what it says it does.
        public let command, summary: String
        public let settings: [Fact]
        /// What each source was for, by its asset id, such as "Material".
        public let roles: [String: String]
        public init(command: String, summary: String = "", settings: [Fact] = [], roles: [String: String] = [:]) {
            self.command = command; self.summary = summary; self.settings = settings; self.roles = roles
        }
    }
    public struct Link: Hashable {
        public let path: String
        /// Whether a person on this Mac let the project read it.
        public let isAllowed: Bool
        public init(path: String, isAllowed: Bool) { self.path = path; self.isAllowed = isAllowed }
    }
    public init(id: String, name: String, kind: String, tool: String, state: AssetState = .current, facts: [Fact] = [],
                sources: [String] = [], origin: Origin? = nil, link: Link? = nil, caption: String? = nil, picture: CGImage? = nil) {
        self.id = id; self.name = name; self.kind = kind; self.tool = tool; self.state = state; self.facts = facts
        self.sources = sources; self.origin = origin; self.link = link; self.caption = caption; self.picture = picture
    }
    /// A link that came with the project and that nobody has looked at yet.
    public var needsPermission: Bool { link?.isAllowed == false }
}

public struct ShellEvent: Identifiable, Hashable {
    public let id: Int
    public let time, text, command: String
    public let caller: Caller
    public let failed: Bool
    public init(id: Int, time: String, text: String, command: String, caller: Caller, failed: Bool = false) {
        self.id = id; self.time = time; self.text = text; self.command = command; self.caller = caller; self.failed = failed
    }
}

public enum ShellAction: Hashable {
    case importFiles, export, undo, redo
    case rebuildAll, rebuild(String), makeVariations(String), remove(String), acceptChange(String), rename(String), sendToGame(String)
    case showVersions(String)
    case allowLink(String), showInFinder(String)
    case approve(Int), allowSession(Int), cancelJob(Int), resumeJob(Int), showLog(Int)
    case run(String)                   // a command name, from the command list
}

/// What the window shows. The app fills it from the project; previews fill it with samples.
@MainActor @Observable public final class ShellModel {
    public enum Drawer: String, CaseIterable, Identifiable { case jobs, log, agent; public var id: Self { self } }

    public var projectName = ""
    public var tools: [ToolStyle] = []
    public var assets: [ShellAsset] = []
    public var jobs: [JobStatus] = []
    public var events: [ShellEvent] = []
    public var commands: [(name: String, summary: String)] = []
    public var undoName: String?
    public var redoName: String?

    public var tabs: [String] = []
    /// Assets in windows of their own. They are in no tab.
    public var apart: [String] = []
    /// Those whose window shows the inspector.
    public var apartWithInspector: Set<String> = []
    /// Assets whose editor has edits that aren't saved yet.
    public var unsaved: Set<String> = []
    /// The asset open in front; nil shows the whole project.
    public var active: String? { didSet { if active != oldValue { showDetails = false; quickLook = nil; compare.pair = nil } } }
    /// The person's choice for the window's own inspector.
    public var showInspector = true
    /// Never beside a studio's own inspector: with both, the columns don't fit, and AppKit may lay them out forever.
    public var inspectorIsOpen: Bool {
        get { showInspector && !editorHasInspector }
        set { if !editorHasInspector { showInspector = newValue } }
    }
    /// What the inspector would say, over the front tab, while a studio's own inspector has its place.
    public var showDetails = false
    /// Kinds whose editor has an inspector of its own.
    @ObservationIgnored public var ownInspector: Set<String> = []
    /// Kinds that a running game can receive.
    @ObservationIgnored public var forGames: Set<String> = []
    /// Kinds that can be made again with other settings, as a sheet of variations.
    @ObservationIgnored public var varying: Set<String> = []
    public func canVary(_ asset: ShellAsset) -> Bool {
        varying.contains(asset.kind) && !asset.needsPermission && (asset.state == .current || asset.state == .outOfDate)
    }
    /// The two assets shown side by side.
    public let compare = CompareState()
    public var editorHasInspector: Bool { activeAsset.map { ownInspector.contains($0.kind) } ?? false }
    /// Closed at first. Only the person closes it, so that is remembered.
    public var drawer: Drawer? { didSet { keptClosed = drawer == nil } }
    @ObservationIgnored private var keptClosed = false
    public var showCommands = false
    public var search = ""
    /// Counts up each time the person asks for the search field, Command-F.
    public private(set) var searches = 0
    public func find() { searches += 1 }

    // The board.
    public var boardOrder = BoardOrder.links
    /// Only this tool's assets.
    public var boardTool: String?
    /// Only what is out of date, changed outside, missing or not allowed yet.
    public var boardNeedsWork = false
    /// The card under the pointer, or the one the arrow keys reached.
    public var marked: String?
    /// The pointer marked it, so the board must not scroll.
    @ObservationIgnored var pointed = false
    /// The asset shown large over the window.
    public var quickLook: String?
    /// Pictures that make a card move. nil when this kind has none.
    @ObservationIgnored public var play: @MainActor (ShellAsset) async -> CardPlay? = { _ in nil }

    @ObservationIgnored public var perform: (ShellAction) -> Void = { _ in }
    /// Returns a tool's own editor, or nil to show the plain viewer.
    @ObservationIgnored public var editor: (ShellAsset) -> AnyView? = { _ in nil }
    /// A tool's own settings as Form sections. They sit in the inspector under the asset's name.
    @ObservationIgnored public var settings: (ShellAsset) -> AnyView? = { _ in nil }
    /// Tools that can make something from this asset, such as Neural Texture from a material.
    @ObservationIgnored public var makers: (ShellAsset) -> [ToolStyle] = { _ in [] }
    /// The view that makes it. It takes the asset's place in the same tab until the person goes back.
    @ObservationIgnored public var maker: (ShellAsset, ToolStyle) -> AnyView? = { _, _ in nil }
    /// Asset id to the tool now making something from it.
    public var making: [String: String] = [:]

    /// A sentence when another program trains now. Shown before a job on the GPU starts.
    @ObservationIgnored public var trainingWarning: () async -> String? = { nil }

    /// Asked before a tab closes. Return false to keep it, for example to ask about unsaved edits first.
    @ObservationIgnored public var mayClose: (String) -> Bool = { _ in true }
    /// Asked before an asset goes to a window of its own or back. Return false while something in its view would be lost.
    @ObservationIgnored public var mayMove: (String) -> Bool = { _ in true }
    /// Opens the asset's own window or brings it to the front.
    @ObservationIgnored public var showApart: (String) -> Void = { _ in }

    public init() {}

    public func style(_ tool: String) -> ToolStyle {
        tools.first { $0.id == tool } ?? ToolStyle(id: tool, name: tool.capitalized, symbol: "shippingbox", accent: 0x7A7F87)
    }
    public func asset(_ id: String?) -> ShellAsset? { assets.first { $0.id == id } }
    var activeAsset: ShellAsset? { asset(active) }
    var tint: Color { activeAsset.map { style(making[$0.id] ?? $0.tool).ink } ?? .accentColor }
    var waiting: [JobStatus] { jobs.filter { $0.state == .waitingForApproval } }
    var running: [JobStatus] { jobs.filter { $0.state == .running || $0.state == .stopping } }

    /// A stopped job says so when it saved its state. The button goes away once a newer job goes on from there.
    func canResume(_ job: JobStatus) -> Bool {
        guard job.state == .canceled || job.state == .failed, job.metrics["resume"]?.stringValue != nil else { return false }
        return !jobs.contains {
            $0.request.command == job.request.command && $0.request.input["resume"]?.intValue == job.id && (!$0.state.isFinished || $0.state == .done)
        }
    }

    /// Shows the jobs because one started or waits, unless the person closed the panel or reads something else in it.
    public func showJobs() { if drawer == nil, !keptClosed { drawer = .jobs } }

    public func open(_ id: String) {
        if apart.contains(id) { return showApart(id) }
        if !tabs.contains(id) { tabs.append(id) }
        active = id
    }
    /// Closes every other tab. One with unsaved edits asks first.
    public func closeOthers(_ id: String) { for other in tabs where other != id { close(other) } }
    public func close(_ id: String) {
        guard mayClose(id) else { return }
        leaveTab(id)
        leaveWindow(id)
        making[id] = nil
    }

    /// Gives the asset a window of its own. Its tab goes, and its editor stays as it is, with unsaved edits and undo.
    public func openInWindow(_ id: String) {
        guard !apart.contains(id) else { return showApart(id) }
        guard mayMove(id), asset(id) != nil else { return }
        leaveTab(id)
        apart.append(id)
        apartWithInspector.insert(id)
        showApart(id)
    }
    /// Back to a tab of the project's window, in front.
    public func moveBack(_ id: String) {
        guard apart.contains(id), mayMove(id) else { return }
        leaveWindow(id)
        open(id)
    }

    public func inspector(of id: String) -> Binding<Bool> {
        Binding { self.apartWithInspector.contains(id) } set: { if $0 { self.apartWithInspector.insert(id) } else { self.apartWithInspector.remove(id) } }
    }

    private func leaveTab(_ id: String) {
        guard let i = tabs.firstIndex(of: id) else { return }
        tabs.remove(at: i)
        if active == id { active = tabs.isEmpty ? nil : tabs[min(i, tabs.count - 1)] }
    }
    public func leaveWindow(_ id: String) {
        apart.removeAll { $0 == id }
        apartWithInspector.remove(id)
    }
}
