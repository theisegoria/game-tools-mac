import GTCore
import SwiftUI

/// What the table under two compared assets says. The app fills it in.
public struct Comparison: Hashable {
    public struct Row: Sendable, Hashable {
        public let label, first, second: String
        public init(_ label: String, _ first: String, _ second: String) { self.label = label; self.first = first; self.second = second }
    }
    /// How the two were made.
    public var settings: [Row]
    /// What came of it.
    public var results: [Row]
    /// How close a made asset is to its source. These numbers belong to both together.
    public var closeness: [ShellAsset.Fact]
    /// Why there is less to see than expected.
    public var problem: String?
    public init(settings: [Row] = [], results: [Row] = [], closeness: [ShellAsset.Fact] = [], problem: String? = nil) {
        self.settings = settings; self.results = results; self.closeness = closeness; self.problem = problem
    }
    var isEqual: Bool { settings.isEmpty && results.isEmpty && closeness.isEmpty && problem == nil }
}

/// Which two assets are shown over the window, and where their pictures and differences come from.
@MainActor @Observable public final class CompareState {
    public struct Pair: Hashable, Sendable {
        public let first, second: String
        public init(_ first: String, _ second: String) { self.first = first; self.second = second }
    }
    /// One picture of an asset, such as its normal map.
    public struct Map: Hashable, Identifiable, Sendable {
        public let id, name: String
        public init(id: String, name: String) { self.id = id; self.name = name }
    }
    /// A kind that can also be compared with what it was made from.
    public struct Mixed: Hashable, Sendable {
        public let made, source: String
        public init(made: String, source: String) { self.made = made; self.source = source }
    }

    public var pair: Pair?
    @ObservationIgnored public var mixed: Set<Mixed> = []
    /// The maps both have. Empty for a kind with only the one picture.
    @ObservationIgnored public var maps: @MainActor (ShellAsset, ShellAsset) async -> [Map] = { _, _ in [] }
    /// The asset's picture, or that of one map.
    @ObservationIgnored public var picture: @MainActor (ShellAsset, Map?) async -> CGImage? = { asset, _ in asset.picture }
    @ObservationIgnored public var differences: @MainActor (ShellAsset, ShellAsset) async -> Comparison = { _, _ in Comparison() }

    public init() {}
}

extension ShellModel {
    /// Whether one of the two was made from the other, and their kinds can be shown together.
    func isMadeFrom(_ a: ShellAsset, _ b: ShellAsset) -> Bool {
        func made(_ x: ShellAsset, _ y: ShellAsset) -> Bool { x.sources.contains(y.id) && compare.mixed.contains(.init(made: x.kind, source: y.kind)) }
        return made(a, b) || made(b, a)
    }

    /// What an asset can be compared with. Its own sources come first, then what was made from the same, then the rest by name.
    func comparable(with asset: ShellAsset) -> [ShellAsset] {
        guard Self.isThere(asset) else { return [] }
        let own = Set(asset.sources)
        func rank(_ other: ShellAsset) -> Int { own.contains(other.id) || other.sources.contains(asset.id) ? 0 : own.isDisjoint(with: other.sources) ? 2 : 1 }
        return assets.filter { $0.id != asset.id && Self.isThere($0) && ($0.kind == asset.kind || isMadeFrom(asset, $0)) }
            .map { (rank($0), $0) }
            .sorted { a, b in
                guard a.0 == b.0 else { return a.0 < b.0 }
                let order = a.1.name.localizedStandardCompare(b.1.name)
                return order == .orderedSame ? a.1.id < b.1.id : order == .orderedAscending
            }
            .map(\.1)
    }
    private static func isThere(_ asset: ShellAsset) -> Bool { asset.state != .missing && !asset.needsPermission }
}

/// "Compare With…" and what fits, for an asset's menu and the menu bar.
public struct CompareMenu: View {
    let model: ShellModel
    let asset: ShellAsset
    static let most = 40
    public init(model: ShellModel, asset: ShellAsset) { self.model = model; self.asset = asset }
    public var body: some View {
        let others = model.comparable(with: asset)
        Menu("Compare With…") {
            ForEach(others.prefix(Self.most)) { other in
                Button { model.quickLook = nil; model.compare.pair = .init(asset.id, other.id) } label: { Text(verbatim: other.tool == asset.tool ? other.name : "\(other.name) (\(model.style(other.tool).name))") }
            }
            if others.count > Self.most {
                Divider()
                Text("Only the first \(Self.most) are listed")
            }
        }
        .disabled(others.isEmpty)
    }
}

/// Shows the pair that was chosen, over the window.
struct CompareOverlay: View {
    let model: ShellModel
    var body: some View {
        ZStack {
            if !model.showCommands, let pair = model.compare.pair, let first = model.asset(pair.first), let second = model.asset(pair.second) {
                CompareView(model: model, first: first, second: second).id(pair).transition(.opacity.combined(with: .scale(0.97)))
            }
        }
        .moves(.snappy(duration: 0.2), value: model.compare.pair)
    }
}

/// How far the pictures are zoomed in, and on what. Both follow the same one, so it counts in parts of a picture and not in points.
struct CompareZoom: Equatable {
    static let range: ClosedRange<CGFloat> = 1...16
    private(set) var scale: CGFloat = 1
    /// The place of the picture that is in the middle of the view, from 0 to 1.
    private(set) var center = CGPoint(x: 0.5, y: 0.5)

    /// The size of a whole picture in a view, before zooming.
    static func fit(_ picture: CGSize, in view: CGSize) -> CGSize {
        guard picture.width > 0, picture.height > 0 else { return .zero }
        let scale = min(view.width / picture.width, view.height / picture.height)
        return CGSize(width: picture.width * scale, height: picture.height * scale)
    }
    /// How far the picture is moved from the middle of the view.
    func offset(of size: CGSize, in view: CGSize) -> CGSize {
        let c = held(center, size, view)
        return CGSize(width: (0.5 - c.x) * size.width * scale, height: (0.5 - c.y) * size.height * scale)
    }
    /// `point` counts from the middle of the view, and what is under it stays there.
    mutating func zoom(to wanted: CGFloat, at point: CGPoint = .zero, size: CGSize, in view: CGSize) {
        let next = min(max(wanted, Self.range.lowerBound), Self.range.upperBound)
        guard size.width > 0, size.height > 0, next.isFinite else { return }
        let c = held(center, size, view)
        let x = c.x + point.x / size.width * (1 / scale - 1 / next), y = c.y + point.y / size.height * (1 / scale - 1 / next)
        scale = next
        center = held(CGPoint(x: x, y: y), size, view)
    }
    mutating func pan(by move: CGSize, size: CGSize, in view: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let c = held(center, size, view)
        center = held(CGPoint(x: c.x - move.width / (size.width * scale), y: c.y - move.height / (size.height * scale)), size, view)
    }
    /// The edges of a picture don't come further in than the edges of the view. What fits stays in the middle.
    private func held(_ c: CGPoint, _ size: CGSize, _ view: CGSize) -> CGPoint {
        func hold(_ value: CGFloat, _ length: CGFloat, _ room: CGFloat) -> CGFloat {
            let half = length > 0 ? room / 2 / (length * scale) : 1
            return half >= 0.5 ? 0.5 : min(max(value, half), 1 - half)
        }
        return CGPoint(x: hold(c.x, size.width, view.width), y: hold(c.y, size.height, view.height))
    }
}

/// Two assets over the window: their pictures, and below them what is different.
struct CompareView: View {
    enum Mode: String { case beside, divider }
    let model: ShellModel
    let first, second: ShellAsset
    @AppStorage("compareMode") private var mode = Mode.beside
    @State private var maps: [CompareState.Map] = []
    @State private var map: CompareState.Map?
    @State private var pictures: Pictures
    @State private var isLoading = true
    @State private var found: Comparison?
    @State private var zoom = CompareZoom()
    /// Where the divider is, from 0 to 1.
    @State private var split = 0.5
    /// The room of one picture, for the keys and buttons.
    @State private var room = CGSize(width: 400, height: 400)
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    /// Both change at once, so that never a map of one stands beside another map of the other.
    struct Pictures { var first, second: CGImage? }
    private struct Wish: Hashable { let first, second: ShellAsset; var map: CompareState.Map? }

    init(model: ShellModel, first: ShellAsset, second: ShellAsset, mode: Mode? = nil) {
        self.model = model; self.first = first; self.second = second
        _pictures = State(initialValue: Pictures(first: first.picture, second: second.picture))
        // Only tests and previews say which.
        if let mode { _mode = AppStorage(wrappedValue: mode, "compareMode.\(mode.rawValue)") }
    }

    var body: some View {
        GeometryReader { window in
            ZStack {
                Color.black.opacity(0.32).ignoresSafeArea().onTapGesture(perform: close).accessibilityHidden(true)
                VStack(spacing: 12) {
                    bar
                    stage.frame(maxWidth: .infinity, maxHeight: .infinity)
                    CompareTable(first: first.name, second: second.name, found: found)
                        .frame(height: min(220, window.size.height * 0.3))
                }
                .padding(16)
                .frame(width: min(window.size.width - 48, 1240), height: min(window.size.height - 40, 960))
                // Not glass: there is small text to read, and what lies behind would tint the pictures.
                .background {
                    RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)).shadow(color: .black.opacity(0.35), radius: 24, y: 10)
                }
                .overlay { RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(.primary.opacity(0.12)) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
        .accessibilityLabel(Text("Comparison of \(first.name) and \(second.name)"))
        .focusable().focused($focused).focusEffectDisabled()
        .onAppear { focused = true }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], action: arrow)
        .onKeyPress(characters: CharacterSet(charactersIn: "+=-0")) { press in
            switch press.characters { case "-": step(1 / 1.5); case "0": reset(); default: step(1.5) }
            return .handled
        }
        .onExitCommand(perform: close)
        .task(id: Wish(first: first, second: second)) {
            let maps = await model.compare.maps(first, second)
            guard !Task.isCancelled else { return }
            self.maps = maps
            if map.map({ !maps.contains($0) }) ?? true { map = maps.first }
        }
        .task(id: Wish(first: first, second: second, map: map)) {
            isLoading = true
            let one = await model.compare.picture(first, map)
            guard !Task.isCancelled else { return }
            let two = await model.compare.picture(second, map)
            guard !Task.isCancelled else { return }
            pictures = Pictures(first: one, second: two)
            isLoading = false
        }
        .task(id: Wish(first: first, second: second)) {
            found = nil
            let answer = await model.compare.differences(first, second)
            if !Task.isCancelled { found = answer }
        }
    }

    private func close() { model.compare.pair = nil }

    // MARK: Bar

    private var bar: some View {
        HStack(spacing: 10) {
            Picker("How to compare", selection: $mode) {
                Label("Side by Side", systemImage: "rectangle.split.2x1").tag(Mode.beside)
                Label("With a Divider", systemImage: "square.and.line.vertical.and.square").tag(Mode.divider)
            }
            .pickerStyle(.segmented).labelStyle(.iconOnly).labelsHidden().fixedSize()
            .help("Show the pictures side by side, or one over the other with a divider")
            if maps.count > 1 {
                Picker("Map to compare", selection: $map) {
                    ForEach(maps) { Text(verbatim: $0.name).tag(Optional($0)) }
                }
                .labelsHidden().fixedSize().help("Map to compare")
            }
            if isLoading { ProgressView().controlSize(.small).accessibilityLabel(Text("Loading the pictures")) }
            Spacer(minLength: 8)
            Button("Zoom Out", systemImage: "minus.magnifyingglass") { step(1 / 1.5) }.disabled(zoom.scale <= CompareZoom.range.lowerBound).help("Zoom Out")
            Button { reset() } label: { Text(zoom.scale, format: .percent.precision(.fractionLength(0))).monospacedDigit().frame(minWidth: 46) }
                .help("Show the whole picture").accessibilityLabel("Show the whole picture")
                .accessibilityValue(Text(zoom.scale, format: .percent.precision(.fractionLength(0))))
            Button("Zoom In", systemImage: "plus.magnifyingglass") { step(1.5) }.disabled(zoom.scale >= CompareZoom.range.upperBound).help("Zoom In")
            Button("Close", systemImage: "xmark", action: close).keyboardShortcut(.cancelAction).help("Close")
        }
        .labelStyle(.iconOnly)
    }

    // MARK: Pictures

    @ViewBuilder private var stage: some View {
        switch mode {
        case .beside:
            HStack(spacing: 12) {
                VStack(spacing: 6) { pane([pictures.first]); caption(first) }
                VStack(spacing: 6) { pane([pictures.second]); caption(second) }
            }
        case .divider:
            VStack(spacing: 6) {
                pane([pictures.first, pictures.second])
                HStack { caption(first); Spacer(minLength: 12); caption(second) }
            }
        }
    }

    private func caption(_ asset: ShellAsset) -> some View {
        HStack(spacing: 6) {
            ToolMark(style: model.style(asset.tool), size: 18)
            Text(verbatim: asset.name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            Text(verbatim: model.style(asset.tool).name).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
        .help(asset.name)
    }

    /// One room with one picture, or with two and the divider between them.
    private func pane(_ shown: [CGImage?]) -> some View {
        GeometryReader { space in
            ZStack {
                if shown.count == 2 {
                    ComparePicture(image: shown[0], zoom: zoom).mask(alignment: .leading) { Rectangle().frame(width: space.size.width * split) }
                    ComparePicture(image: shown[1], zoom: zoom).mask(alignment: .trailing) { Rectangle().frame(width: space.size.width * (1 - split)) }
                } else {
                    ComparePicture(image: shown[0], zoom: zoom)
                }
            }
            .frame(width: space.size.width, height: space.size.height)
            .contentShape(.rect)
            .modifier(CompareGestures(zoom: $zoom, size: size(in: space.size), room: space.size))
            .overlay { if shown.count == 2 { CompareDivider(split: $split) } }
            .onChange(of: space.size, initial: true) { room = space.size }
        }
        .background(.quaternary.opacity(0.5))
        .clipShape(.rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.12)) }
    }

    private func size(in room: CGSize) -> CGSize {
        let image = pictures.first ?? pictures.second
        return CompareZoom.fit(image.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 1, height: 1), in: room)
    }

    // MARK: Keys

    private func arrow(_ press: KeyPress) -> KeyPress.Result {
        let across: CGFloat = press.key == .leftArrow ? -1 : press.key == .rightArrow ? 1 : 0
        if mode == .divider, across != 0, !press.modifiers.contains(.shift) {
            split = CompareDivider.moved(split, by: across * (press.modifiers.contains(.option) ? 0.01 : 0.05))
        } else {
            // Shows more of the side that the arrow points to.
            let down: CGFloat = press.key == .upArrow ? -1 : press.key == .downArrow ? 1 : 0
            zoom.pan(by: CGSize(width: -across * 60, height: -down * 60), size: size(in: room), in: room)
        }
        return .handled
    }
    private func step(_ factor: CGFloat) {
        withAnimation(still ? nil : .snappy(duration: 0.18)) { zoom.zoom(to: zoom.scale * factor, size: size(in: room), in: room) }
    }
    private func reset() { withAnimation(still ? nil : .snappy(duration: 0.18)) { zoom = CompareZoom() } }
}

private struct ComparePicture: View {
    let image: CGImage?
    let zoom: CompareZoom
    var body: some View {
        GeometryReader { space in
            if let image {
                let size = CompareZoom.fit(CGSize(width: image.width, height: image.height), in: space.size), offset = zoom.offset(of: size, in: space.size)
                Image(decorative: image, scale: 1).resizable()
                    // Close up, each pixel is to be seen as it is.
                    .interpolation(size.width * zoom.scale > CGFloat(image.width) * 2 ? .none : .high)
                    .frame(width: size.width * zoom.scale, height: size.height * zoom.scale)
                    .position(x: space.size.width / 2 + offset.width, y: space.size.height / 2 + offset.height)
            } else {
                Label("There is no picture to show", systemImage: "photo").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .clipped()
    }
}

/// Drag to move, pinch or click twice to zoom.
private struct CompareGestures: ViewModifier {
    @Binding var zoom: CompareZoom
    let size, room: CGSize
    @State private var dragged = CGSize.zero
    @State private var pinched: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        content
            .gesture(DragGesture(minimumDistance: 2).onChanged { value in
                let move = value.translation
                zoom.pan(by: CGSize(width: move.width - dragged.width, height: move.height - dragged.height), size: size, in: room)
                dragged = move
            }.onEnded { _ in dragged = .zero })
            .simultaneousGesture(MagnifyGesture().onChanged { value in
                zoom.zoom(to: zoom.scale * value.magnification / pinched, at: middle(value.startLocation), size: size, in: room)
                pinched = value.magnification
            }.onEnded { _ in pinched = 1 })
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { value in
                withAnimation(still ? nil : .snappy(duration: 0.2)) {
                    if zoom.scale > 1 { zoom = CompareZoom() } else { zoom.zoom(to: 4, at: middle(value.location), size: size, in: room) }
                }
            })
            .pointerStyle(zoom.scale > 1 ? .grabIdle : nil)
    }
    private func middle(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x - room.width / 2, y: point.y - room.height / 2) }
}

/// The line between two pictures.
struct CompareDivider: View {
    @Binding var split: Double
    static func moved(_ split: Double, by step: Double) -> Double { min(max(split + step, 0), 1) }

    var body: some View {
        GeometryReader { space in
            // At the ends the handle stays where it can be reached.
            let width = space.size.width, x = width * split, held = min(max(x, 16), max(width - 16, 16))
            ZStack {
                Rectangle().fill(.white).frame(width: 2).shadow(color: .black.opacity(0.6), radius: 2).offset(x: x - held)
                Circle().fill(.white).frame(width: 28, height: 28).shadow(color: .black.opacity(0.45), radius: 3)
                    .overlay { Image(systemName: "arrow.left.and.right").font(.caption.weight(.bold)).foregroundStyle(.black) }
            }
            .frame(width: 32, height: space.size.height).contentShape(.rect)
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("compare.divider")).onChanged { value in
                if width > 0 { split = min(max(value.location.x / width, 0), 1) }
            })
            .accessibilityElement()
            .accessibilityLabel(Text("Divider between the pictures"))
            .accessibilityValue(Text(split, format: .percent.precision(.fractionLength(0))))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: split = Self.moved(split, by: 0.05)
                case .decrement: split = Self.moved(split, by: -0.05)
                @unknown default: break
                }
            }
            .position(x: held, y: space.size.height / 2)
        }
        .coordinateSpace(.named("compare.divider"))
    }
}

/// The differences, as Settings and Results.
struct CompareTable: View {
    let first, second: String
    let found: Comparison?
    var body: some View {
        Group {
            if let found {
                if found.isEqual {
                    Label("No differences", systemImage: "equal.circle").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView { table(found).padding(.horizontal, 12).padding(.vertical, 8) }
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityLabel(Text("Looking for differences"))
            }
        }
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
    }

    private func table(_ found: Comparison) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let problem = found.problem { Label { Text(verbatim: problem) } icon: { Image(systemName: "exclamationmark.triangle") }.foregroundStyle(Color.attention) }
            if !found.settings.isEmpty || !found.results.isEmpty {
                line(Text(verbatim: ""), Text(verbatim: first), Text(verbatim: second)).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).accessibilityHidden(true)
            }
            group(Text("Settings"), found.settings)
            group(Text("Measured results"), found.results)
            if !found.closeness.isEmpty {
                title(Text("How close they are"))
                ForEach(Array(found.closeness.enumerated()), id: \.offset) { _, fact in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(verbatim: fact.label).foregroundStyle(.secondary).frame(width: 220, alignment: .leading)
                        Text(verbatim: fact.value).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .font(.callout).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func group(_ name: Text, _ rows: [Comparison.Row]) -> some View {
        if !rows.isEmpty {
            title(name)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                line(Text(verbatim: row.label).foregroundStyle(.secondary), Text(verbatim: row.first), Text(verbatim: row.second))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: row.label))
                    .accessibilityValue(Text(verbatim: "\(first): \(row.first), \(second): \(row.second)"))
            }
        }
    }
    private func title(_ name: Text) -> some View { name.font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 5).accessibilityAddTraits(.isHeader) }
    private func line(_ label: some View, _ one: Text, _ two: Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            label.frame(width: 220, alignment: .leading)
            one.frame(maxWidth: .infinity, alignment: .leading)
            two.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
