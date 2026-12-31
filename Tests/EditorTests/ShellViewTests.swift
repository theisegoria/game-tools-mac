import AppKit
import GTCore
import SwiftUI
import Testing
@testable import GTShell
@testable import StudioEditors

/// The window's own views with awkward content: long names, many assets, every job state.
@Suite(.serialized) @MainActor struct ShellViewTests {
    static let long = "Courtyard_wall_weathered_brick_with_moss_and_repairs_v12_final"
    /// The room for an asset in the smallest window, with the sidebar and the inspector open.
    static let narrow: CGFloat = 460

    static func model(_ assets: [ShellAsset] = []) -> ShellModel {
        let m = ShellModel()
        m.projectName = "Courtyard"
        m.tools = [.init(id: "material", name: "Material Lab", symbol: "circle.lefthalf.filled", accent: 0xC26A3D),
                   .init(id: "texture", name: "Neural Texture", symbol: "square.grid.3x3.fill", accent: 0x2F7BD9),
                   .init(id: "haptic", name: "Haptic Composer", symbol: "waveform", accent: 0x8B5CF6)]
        m.assets = assets
        m.commands = (0..<60).map { ("material.step\($0)", $0 == 0 ? "Work out ambient occlusion, cavity, slope and bent normals again for every map of a material" : "Change a material's recipe \($0)") }
        return m
    }
    static func asset(_ id: String, _ name: String, _ tool: String = "material", _ state: AssetState = .current, from: [String] = []) -> ShellAsset {
        ShellAsset(id: id, name: name, kind: tool == "texture" ? "ntex" : tool, tool: tool, state: state,
                   facts: [.init("Size", "2048 × 2048"), .init("Maps", "8")], sources: from, origin: .init(command: tool + ".import"))
    }
    static func job(_ id: Int, _ name: String, _ state: JobState, _ progress: Double = 0, metrics: JSONValue = [:], message: String = "", error: CommandError? = nil, caller: Caller = .agent) -> JobStatus {
        JobStatus(id: id, request: .init(command: "texture.train", input: [:], lane: .gpu, caller: caller, sources: [], timeLimit: 5400, diskEstimate: 42_000_000,
                                         resultName: name, resultKind: "ntex", tool: "texture"),
                  state: state, progress: progress, message: message, metrics: metrics, error: error, log: "")
    }
    static let failure = CommandError("texture.trainingFailed", "Training stopped after 1,240 of 2,000 steps, because the graphics processor ran out of memory while it was reading the height map.",
                                      next: "Choose a smaller size, or close other apps that use the graphics processor, and train again.")
    static let jobs = [job(9, long, .waitingForApproval), job(8, "Moss", .running, 0.62, metrics: ["step": 1240, "steps": 2000], message: "Step 1240 of 2000", caller: .hand),
                       job(7, "Slate", .paused, 0.3), job(6, "Sand", .queued), job(5, long, .failed, 0.4, error: failure), job(4, "Brick", .done, 1)]

    /// A studio's own columns ask for a lot of width. If that reaches the window's columns, the two move each other within one layout
    /// pass and the window stands still for up to twenty seconds. The window may only see the fixed room a studio gets.
    @Test func aStudiosColumnsDontReachTheWindow() async throws {
        let m = Self.model([Self.asset("a", "Brick"), Self.asset("s", "Arm", "haptic")])
        m.ownInspector = ["haptic"]
        var opened = 0
        m.editor = { $0.id != "s" ? nil : AnyView(NavigationSplitView { Text("Parts").navigationSplitViewColumnWidth(min: 220, ideal: 220) } detail: {
            Text("Stage").frame(minWidth: 450, maxWidth: .infinity, maxHeight: .infinity).inspector(isPresented: .constant(true)) { Text("Pose").inspectorColumnWidth(min: 260, ideal: 260) }.onAppear { opened += 1 }
        }) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 672), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: ShellWindow(model: m))
        window.contentView = view
        defer { window.contentView = nil }
        view.layoutSubtreeIfNeeded()
        let start = ContinuousClock.now
        for id in ["s", "a", "s"] {
            m.open(id)
            for _ in 0..<3 { try await Task.sleep(for: .milliseconds(100)); view.layoutSubtreeIfNeeded() }
            #expect(view.fittingSize.width <= 980 && view.frame.width <= 980, "\(id): \(view.fittingSize)")
        }
        #expect(opened == 2)
        // Generous: a busy Mac takes about two seconds, the old window took far longer.
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    /// The tab and the title come first, then the studio, which can take the cursor. A tab that is closed at once builds nothing.
    @Test func aStudioComesOneTurnLater() async throws {
        struct Studio: View {
            let appeared: () -> Void
            @FocusState private var isFocused: Bool
            @State private var name = "Arm"
            var body: some View { TextField("Name", text: $name).focused($isFocused).onAppear { appeared(); isFocused = true } }
        }
        let m = Self.model([Self.asset("a", "Brick"), Self.asset("s", "Arm", "haptic")])
        m.ownInspector = ["haptic"]
        var opened = 0
        m.editor = { asset in AnyView(Studio { if asset.id == "s" { opened += 1 } }) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 672), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: ShellWindow(model: m))
        window.contentView = view
        defer { window.contentView = nil }
        view.layoutSubtreeIfNeeded()
        func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields) }

        m.open("s")
        view.layoutSubtreeIfNeeded()
        #expect(opened == 0 && m.active == "s")
        m.close("s")
        for _ in 0..<4 { try await Task.sleep(for: .milliseconds(50)); view.layoutSubtreeIfNeeded() }
        #expect(opened == 0)

        m.open("s")
        view.layoutSubtreeIfNeeded()
        #expect(opened == 0)
        for _ in 0..<100 where opened == 0 { try await Task.sleep(for: .milliseconds(20)); view.layoutSubtreeIfNeeded() }
        #expect(opened == 1)
        for _ in 0..<5 { try await Task.sleep(for: .milliseconds(20)); view.layoutSubtreeIfNeeded() }
        let name = try #require(fields(view).first { $0.stringValue == "Arm" && $0.isEditable })
        #expect(name.currentEditor() != nil, "the studio asked for the cursor")

        // The app's own editors are quick, so they don't wait.
        m.ownInspector = []
        opened = 0
        m.close("s"); m.open("s")
        view.layoutSubtreeIfNeeded()
        #expect(opened == 1)
    }

    /// The same in a window of its own. The project's window lets go of the view first, so that there are never two of them.
    @Test func aStudioMovesToItsOwnWindow() async throws {
        let m = Self.model([Self.asset("a", "Brick"), Self.asset("s", "Arm", "haptic")])
        m.ownInspector = ["haptic"]
        var shown = 0, most = 0, opened = 0
        m.editor = { _ in AnyView(Color.clear.onAppear { shown += 1; opened += 1; most = max(most, shown) }.onDisappear { shown -= 1 }) }
        func window(_ root: some View) -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 672), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: root)
            window.contentView?.layoutSubtreeIfNeeded()
            return window
        }
        m.open("s")
        let main = window(ShellWindow(model: m))
        defer { main.contentView = nil }
        for _ in 0..<100 where opened == 0 { try await Task.sleep(for: .milliseconds(20)); main.contentView?.layoutSubtreeIfNeeded() }
        #expect(opened == 1)

        m.openInWindow("s")
        main.contentView?.layoutSubtreeIfNeeded()
        let own = window(AssetWindowView(model: m, id: "s"))
        defer { own.contentView = nil }
        #expect(opened == 1, "the placeholder comes first")
        for _ in 0..<100 where opened == 1 { try await Task.sleep(for: .milliseconds(20)); own.contentView?.layoutSubtreeIfNeeded() }
        #expect(opened == 2 && shown == 1 && most == 1)
        #expect(m.active == nil && m.tabs.isEmpty)
    }

    static func busy() -> ShellModel {
        let m = model([asset("a", long), asset("b", "Slate"), asset("d", long, "texture", .outOfDate, from: ["a"]),
                       asset("e", "Contacts", "haptic", .changedOutside, from: ["a"]), asset("f", "Steps", "haptic", .missing, from: ["a"]),
                       asset("g", "Rain", "haptic", from: ["a"])])
        m.jobs = jobs
        m.undoName = "Change \(long)"
        m.events = [.init(id: 3, time: "14:32", text: failure.message, command: "texture.train", caller: .agent, failed: true),
                    .init(id: 2, time: "14:31", text: "Changed Brick", command: "material.derive", caller: .agent),
                    .init(id: 1, time: "14:20", text: "Imported Brick", command: "material.import", caller: .hand)]
        return m
    }
    static func many() -> ShellModel {
        let m = model((0..<200).map { asset("m\($0)", $0 % 7 == 0 ? "\(long) \($0)" : "Stone \($0)") })
        for i in 0..<14 { m.open("m\(i)") }
        return m
    }
    /// The window as the app builds it, with one of the real editors in it.
    static func window(_ name: String, _ m: ShellModel, _ look: Look = Look()) async throws { try await picture(name, ShellWindow(model: m), look) }

    /// Text needs 4.5 to 1 and symbols 3 to 1. A tool may choose any colour.
    @Test func everyToolColourCanBeRead() {
        #expect(abs(Contrast.ratio(0, 0xFFFFFF) - 21) < 0.01 && Contrast.ratio(0x777777, 0x777777) == 1)
        for accent: UInt32 in [0x4A40C7, 0x30B0C7, 0xC8743A, 0x4A7FD6, 0x6A8F3A, 0x8B5CF6, 0xF2705E, 0xD9A21B, 0x0EA5C6, 0xF59E0B, 0xE8466C, 0x7A7F87, 0xFFFFFF, 0, 0xFFFF00] {
            let style = ToolStyle(id: "x", name: "X", symbol: "circle", accent: accent)
            #expect(Contrast.ratio(style.fillHex, 0xFFFFFF) >= 3, "\(accent)")
            // The light window is a little darker than white, and the dark one a little lighter than black.
            #expect(Contrast.ratio(style.light, 0xF6F6F6) >= 4.5 && Contrast.ratio(style.dark, 0x1E1E1E) >= 4.5, "\(accent)")
        }
        // A colour that can be read already stays as it is.
        #expect(ToolStyle(id: "x", name: "X", symbol: "circle", accent: 0x4A40C7).light == 0x4A40C7)
    }

    @Test func tabsCloseTogetherAndTheInspectorKeepsTheChoice() {
        let m = Self.busy()
        m.ownInspector = ["haptic"]
        for id in ["a", "b", "d", "e"] { m.open(id) }
        #expect(m.editorHasInspector && !m.inspectorIsOpen && m.showInspector)
        m.inspectorIsOpen = true
        m.showDetails = true
        #expect(!m.inspectorIsOpen)
        m.mayClose = { $0 != "b" }
        m.closeOthers("d")
        #expect(m.tabs == ["b", "d"] && m.active == "d" && m.inspectorIsOpen && !m.showDetails)
    }

    @Test func drawsEveryState() async throws {
        var small = Look.small, japanese = Look(japanese: true), dark = Look(dark: true)
        try await Self.window("board", Self.busy())
        small.japanese = true; small.dark = true
        let open = Self.busy(); open.open("d"); open.drawer = .jobs
        try await Self.window("jobs-small-ja-dark", open, small)
        small.dark = false; japanese.contrast = true
        try await Self.window("jobs-small-ja", open, small)
        try await Self.window("jobs-small", open, .small)
        try await Self.window("jobs", open)
        open.active = nil; open.tabs = []; open.drawer = .log
        try await Self.window("log-ja-contrast", open, japanese)
        dark.contrast = true
        open.showCommands = true
        try await Self.window("commands-dark-contrast", open, dark)
        try await Self.window("many-small", Self.many(), .small)
        let empty = Self.model(); empty.drawer = .log
        try await Self.window("empty", empty)
        try await Self.window("empty-small-ja", empty, small)
        let search = Self.many(); search.search = "zzz"
        try await Self.window("search", search)
        // The window's real sidebar is translucent, which a picture without a screen can't show.
        for (name, m, look) in [("", Self.busy(), Look(width: 240, height: 500)), ("-none-ja", search, Look(width: 240, height: 500, japanese: true))] {
            try await picture("sidebar" + name, ProjectSidebar(model: m).scrollContentBackground(.hidden).background(.background), look)
        }
    }

    @Test func drawsTheEditorsInTheSmallestWindow() async throws {
        let look = Look(width: Self.narrow, height: 480), japanese = Look(width: Self.narrow, height: 480, japanese: true)
        typealias T = TextureSample
        let blue = Color(red: 0.18, green: 0.48, blue: 0.85)
        func editor(_ s: TextureSession) -> some View { TextureEditor(session: s).tint(blue).background(.background) }
        let bad = TextureSession(T.context(T.material, [T.job(.failed, error: Self.failure)]), scan: T.scan)
        let strip = TextureSession(T.context(T.texture, [T.job(.running, 0.62, step: 1500)]), scan: T.scan, comparison: T.comparison(), quality: T.quality)
        for (name, look) in [("", look), ("-ja", japanese)] {
            try await picture("texture-compare" + name, editor(strip), look)
            try await picture("texture-settings" + name, editor(T.settings()), look)
            try await picture("texture-running" + name, editor(T.running()), look)
            try await picture("texture-failed" + name, editor(bad), look)
        }
        let folder = try Folder(), made = try MaterialSample.bundle(in: folder.url, size: 128)
        let context = EditorContext(asset: MaterialSample.asset(), url: made.url) { name, _ in CommandAnswer(command: name, output: CommandOutput()) }
        let material = MaterialSession(context, file: try MaterialFile(made.url), preview: made.material)
        for (name, look) in [("", look), ("-ja", japanese)] {
            material.mode = .flat
            try await picture("material-map" + name, MaterialEditor(session: material).background(.background), look)
            material.mode = .solid
            try await picture("material-3d" + name, MaterialEditor(session: material).background(.background), look)
        }
    }

    /// A dropped asset would be in the project but nowhere on screen.
    @Test func everyAssetIsSomewhere() {
        let m = Self.model([Self.asset("a", "A", from: ["b"]), Self.asset("b", "B", from: ["a"]), Self.asset("c", "C", "unknown")])
        #expect(m.usedTools.map(\.id) == ["material", "unknown"])
        #expect(Set(m.board.joined().map(\.id)) == ["a", "b", "c"])
    }

    @Test func theBoardFiltersAndSorts() {
        var old = Self.asset("b", "Beam", from: ["a"]); old.state = .outOfDate
        let m = Self.model([Self.asset("a", "Zinc"), old, Self.asset("c", "Copper", "unknown")])
        func ids() -> [[String]] { m.board.map { $0.map(\.id) } }
        #expect(ids() == [["a", "b"], ["c"]])
        m.boardOrder = .name
        #expect(ids() == [["b"], ["c"], ["a"]])
        m.boardOrder = .tool
        #expect(ids() == [["b"], ["a"], ["c"]])
        m.boardOrder = .links
        m.boardNeedsWork = true
        #expect(ids() == [["b"]])
        m.boardNeedsWork = false; m.boardTool = "unknown"
        #expect(ids() == [["c"]] && m.boardIsFiltered)
        m.boardTool = nil; m.search = "zin"
        #expect(ids() == [["a"]])
    }

    @Test func quickLookGoesFromCardToCard() {
        let m = Self.model([Self.asset("a", "A"), Self.asset("b", "B", from: ["a"]), Self.asset("c", "C")])
        #expect(!m.canQuickLook)
        #expect(m.neighbor(of: nil, 1) == "a" && m.neighbor(of: nil, -1) == "c")
        #expect(m.neighbor(of: "a", 1) == "b" && m.neighbor(of: "c", 1) == "c" && m.neighbor(of: "a", -1) == "a")
        m.marked = "b"
        m.toggleQuickLook()
        #expect(m.quickLook == "b")
        // Opening another asset closes it.
        m.open("a")
        #expect(m.quickLook == nil)
    }

    /// The board is worked out again whenever an asset changes.
    @Test func aLargeBoardIsQuick() {
        let assets = (0..<2000).map { Self.asset("\($0)", "Asset \($0)", from: $0 % 4 == 0 ? [] : ["\($0 - 1)"]) }
        let m = Self.model(assets)
        let time = ContinuousClock().measure { #expect(m.board.count == 500) }
        #expect(time < .seconds(1), "\(time)")
    }

    @Test func aPlaySwingsOrStartsAgain() throws {
        let c = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let f = (0..<3).compactMap { _ in c.makeImage() }
        func order(_ play: CardPlay) -> [Int?] { (0..<6).map { i in f.firstIndex { $0 === play.frame(at: Double(i) + 0.5) } } }
        #expect(order(CardPlay(frames: f, pace: 1)) == [0, 1, 2, 0, 1, 2])
        #expect(order(CardPlay(frames: f, pace: 1, swings: true)) == [0, 1, 2, 1, 0, 1])
        #expect(CardPlay(frames: [], pace: 1).frame(at: 1) == nil)
    }

    @Test func aWorkersMessageIsTranslated() {
        JapaneseText.use(true)
        defer { JapaneseText.use(false) }
        #expect(JobRow.translated("Reading the maps") == "マップを読み込み中")
        #expect(JobRow.translated("Step 1240 of 2000").hasPrefix("ステップ"))
        // Not in the catalog, so it stays as it is, with every number.
        #expect(JobRow.translated("Step 1,240 of 2,000, 36.8 dB, 5% left") == "Step 1,240 of 2,000, 36.8 dB, 5% left")
    }

    /// Nothing in the middle of the window may ask for more room than the smallest window has.
    @Test func stepsThroughTheOpenAssets() {
        let m = Self.model([])
        m.showTab(1)
        #expect(m.active == nil)
        m.tabs = ["a", "b", "c"]
        let seen = [1, 1, 1, 1, -1, -1].map { step in m.showTab(step); return m.active }
        #expect(seen == ["a", "b", "c", "a", "c", "b"])
        // From the whole project, back starts at the last one.
        m.active = nil
        m.showTab(-1)
        #expect(m.active == "c")
    }

    @Test(arguments: [false, true]) func fitsTheSmallestWindow(japanese: Bool) throws {
        let m = Self.busy(), texture = try #require(m.asset("d")), tool = m.style("texture"), w = Self.narrow
        func check(_ what: String, _ view: some View, height: CGFloat? = nil) {
            let taken = size(of: view, width: w, japanese: japanese)
            #expect(taken.width <= w + 0.5, "\(what) is \(taken.width) wide")
            if let height { #expect(taken.height <= height, "\(what) is \(taken.height) high") }
        }
        check("the bar of a maker", MakerBar(model: m, asset: texture, tool: tool), height: 40)
        m.tabs = m.assets.map(\.id)
        check("the open tabs", TabStrip(model: m), height: 41)
        check("the banner", StateBanner(model: m, asset: texture))
        for job in Self.jobs { check("a job, \(job.state)", JobRow(model: m, job: job)) }
        for event in m.events { check("an event", EventRow(event: event)) }
        check("the board", AssetBoard(model: m))
        let compare = TextureEditor(session: TextureSample.compare())
        check("the comparison", compare)
        let folder = try Folder(), made = try MaterialSample.bundle(in: folder.url, size: 64)
        let context = EditorContext(asset: MaterialSample.asset(), url: made.url) { name, _ in CommandAnswer(command: name, output: CommandOutput()) }
        let material = MaterialSession(context, file: try MaterialFile(made.url), preview: made.material)
        check("the preview's controls", MaterialPreviewControls(session: material).padding(EditorMetric.gap), height: 64 + 2)
        check("a run above a texture", RunStrip(session: TextureSample.running(), job: Self.job(1, Self.long, .running, 0.5)), height: 44)
    }
}
