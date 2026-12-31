import GTCore
import SwiftUI

/// Pictures that make a card move while the pointer rests on it.
public struct CardPlay: Sendable {
    public let frames: [CGImage]
    /// Seconds each picture stays.
    public let pace: Double
    /// Back and forth, for something that bends. Otherwise it starts again.
    public let swings: Bool
    public init(frames: [CGImage], pace: Double, swings: Bool = false) { self.frames = frames; self.pace = pace; self.swings = swings }

    func frame(at seconds: Double) -> CGImage? {
        guard !frames.isEmpty else { return nil }
        let step = Int(max(0, seconds) / pace)
        guard swings, frames.count > 1 else { return frames[step % frames.count] }
        let round = step % (2 * frames.count - 2)
        return frames[round < frames.count ? round : 2 * frames.count - 2 - round]
    }
}

public enum BoardOrder: String, CaseIterable, Identifiable { case links, name, tool; public var id: Self { self } }

extension ShellModel {
    /// What the board shows: the assets that fit the search and the filters, in rows of what was made from what.
    var board: [[ShellAsset]] {
        let found = assets.filter {
            (search.isEmpty || $0.name.localizedStandardContains(search)) && (boardTool == nil || $0.tool == boardTool)
                && (!boardNeedsWork || $0.state != .current || $0.needsPermission)
        }
        func byName(_ a: ShellAsset, _ b: ShellAsset) -> Bool {
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
        switch boardOrder {
        case .links: return Self.chains(found)
        case .name: return found.sorted(by: byName).map { [$0] }
        case .tool: return usedTools.flatMap { tool in found.filter { $0.tool == tool.id }.sorted(by: byName) }.map { [$0] }
        }
    }
    var boardIsFiltered: Bool { boardTool != nil || boardNeedsWork }

    /// A made asset sits next to what it was made from. The longest rows come first.
    static func chains(_ assets: [ShellAsset]) -> [[ShellAsset]] {
        let ids = Set(assets.map(\.id))
        var made: [String: [ShellAsset]] = [:]
        for asset in assets { for source in Set(asset.sources) { made[source, default: []].append(asset) } }
        var chains = assets.filter { $0.sources.allSatisfy { !ids.contains($0) } }.map { root in
            var chain = [root], seen: Set = [root.id], i = 0
            while i < chain.count {
                for asset in made[chain[i].id] ?? [] where seen.insert(asset.id).inserted { chain.append(asset) }
                i += 1
            }
            return chain
        }
        // Assets made from each other have no first one. They still belong on the board.
        let shown = Set(chains.joined().map(\.id))
        chains += assets.filter { !shown.contains($0.id) }.map { [$0] }
        return chains.enumerated().sorted { ($1.element.count, $0.offset) < ($0.element.count, $1.offset) }.map(\.element)
    }

    /// The next asset on the board, for the arrow keys. It stops at the ends.
    func neighbor(of id: String?, _ step: Int) -> String? {
        var seen = Set<String>()
        let ids = board.joined().map(\.id).filter { seen.insert($0).inserted }
        guard let id, let i = ids.firstIndex(of: id) else { return step > 0 ? ids.first : ids.last }
        return ids[min(max(i + step, 0), ids.count - 1)]
    }

    /// Shows the marked asset large, or closes that again.
    public func toggleQuickLook() { quickLook = quickLook == nil ? asset(active ?? marked)?.id : nil }
    public var canQuickLook: Bool { quickLook != nil || asset(active ?? marked) != nil }
}

/// Everything in the project.
struct AssetBoard: View {
    @Bindable var model: ShellModel
    @AppStorage("boardCardSize") private var size = 200.0
    @FocusState private var focused: Bool
    /// Where the cards are, for the up and down arrows. Nothing is drawn from it.
    @State private var places = Places()
    private final class Places { var frames: [String: CGRect] = [:] }

    var body: some View {
        let board = model.board
        VStack(spacing: 0) {
            BoardBar(model: model, size: $size)
            if board.isEmpty {
                nothing.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { reader in
                    ScrollView { cards(board) }
                        .onChange(of: model.marked) { if !model.pointed, let id = model.marked { reader.scrollTo(id) } }
                }
            }
        }
        .focusable().focused($focused).focusEffectDisabled()
        .defaultFocus($focused, true)
        .onKeyPress(.space) { model.toggleQuickLook(); return model.quickLook == nil ? .ignored : .handled }
        .onKeyPress(.return) { model.marked.map { model.open($0) } == nil ? .ignored : .handled }
        .onKeyPress(.leftArrow) { mark(model.neighbor(of: model.marked, -1)) }
        .onKeyPress(.rightArrow) { mark(model.neighbor(of: model.marked, 1)) }
        .onKeyPress(.upArrow) { mark(nearest(up: true)) }
        .onKeyPress(.downArrow) { mark(nearest(up: false)) }
        .onChange(of: model.quickLook) { if model.quickLook == nil { focused = true } }
        .onChange(of: model.compare.pair) { if model.compare.pair == nil { focused = true } }
    }

    private func cards(_ board: [[ShellAsset]]) -> some View {
        VStack(alignment: .leading, spacing: 30) {
            ForEach(board.filter { $0.count > 1 }, id: \.first!.id) { chain in
                Rows(spacing: 24) {
                    ForEach(Array(chain.enumerated()), id: \.element.id) { i, asset in
                        HStack(spacing: 0) {
                            if i > 0 { Link(broken: asset.state == .outOfDate) }
                            // The arrow comes from the card before. When that isn't the source, the card names it.
                            card(asset, source: i > 1 && !asset.sources.contains(chain[i - 1].id) ? source(of: asset) : nil)
                        }
                    }
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: size, maximum: size), spacing: 22)], alignment: .leading, spacing: 26) {
                ForEach(board.filter { $0.count == 1 }.flatMap(\.self)) { card($0) }
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coordinateSpace(.named("board"))
    }

    private func card(_ asset: ShellAsset, source: String? = nil) -> some View {
        AssetCard(model: model, asset: asset, size: size, source: source) {
            // A click on a card must not take the cursor out of the search field, but the arrow keys should work where the pointer is.
            if !(NSApp.keyWindow?.firstResponder is NSText) { focused = true }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("board")) } action: { places.frames[asset.id] = $0 }
        .id(asset.id)
    }

    private func mark(_ id: String?) -> KeyPress.Result {
        guard let id else { return .ignored }
        model.pointed = false
        model.marked = id
        if let asset = model.asset(id) { AccessibilityNotification.Announcement(asset.name).post() }
        return .handled
    }

    /// The card in the closest row above or below that is most nearly in line.
    private func nearest(up: Bool) -> String? {
        guard let here = model.marked, let from = places.frames[here] else { return model.neighbor(of: nil, 1) }
        let shown = Set(model.board.joined().map(\.id))
        let others = places.frames.filter { shown.contains($0.key) && (up ? $0.value.maxY <= from.minY : $0.value.minY >= from.maxY) }
        return others.min { a, b in
            func far(_ r: CGRect) -> CGFloat { abs(r.midY - from.midY) * 4 + abs(r.midX - from.midX) }
            return (far(a.value), a.key) < (far(b.value), b.key)
        }?.key ?? here
    }

    @ViewBuilder private var nothing: some View {
        if !model.search.isEmpty, !model.boardIsFiltered { ContentUnavailableView.search(text: model.search) } else {
            ContentUnavailableView {
                Label("Nothing fits this filter", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                if model.boardNeedsWork { Text("Every asset shown here is up to date.") }
            } actions: {
                Button("Show Everything") { model.boardTool = nil; model.boardNeedsWork = false; model.search = "" }
            }
        }
    }

    private func source(of asset: ShellAsset) -> String? { asset.sources.lazy.compactMap { model.asset($0)?.name }.first }

    /// 52 wide, so that two cards of the usual size fit beside each other in the smallest window.
    private struct Link: View {
        let broken: Bool
        var body: some View {
            HStack(spacing: 3) {
                Capsule().frame(width: 12, height: 2)
                Image(systemName: broken ? "clock.arrow.trianglehead.counterclockwise.rotate.90" : "arrow.right").font(.caption.weight(.bold))
                Capsule().frame(width: 12, height: 2)
            }
            .foregroundStyle(broken ? AnyShapeStyle(Color.attention) : AnyShapeStyle(.secondary))
            .frame(width: 52).padding(.bottom, 46)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(broken ? Text("out of date, made from") : Text("made from"))
        }
    }
}

/// What the board shows, in which order and how large.
private struct BoardBar: View {
    @Bindable var model: ShellModel
    @Binding var size: Double
    var body: some View {
        HStack(spacing: 10) {
            Menu {
                Picker("Tool", selection: $model.boardTool) {
                    Text("Every tool").tag(String?.none)
                    ForEach(model.usedTools, id: \.self) { Text($0.name).tag(String?.some($0.id)) }
                }
                .pickerStyle(.inline)
                Toggle("Only what needs attention", isOn: $model.boardNeedsWork)
            } label: {
                Label(model.boardTool.map { model.style($0).name } ?? String(localized: "Filter"),
                      systemImage: model.boardIsFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .labelStyle(.titleAndIcon)
            }
            .fixedSize().help("Choose which assets the board shows")
            Menu {
                Picker("Order", selection: $model.boardOrder) {
                    ForEach(BoardOrder.allCases) { order in
                        switch order { case .links: Text("By what was made from what"); case .name: Text("By name"); case .tool: Text("By tool") }
                    }
                }
                .pickerStyle(.inline)
            } label: { Label("Order", systemImage: "arrow.up.arrow.down").labelStyle(.titleAndIcon) }
            .fixedSize().help("Choose the order of the cards")
            Spacer(minLength: 8)
            Slider(value: $size, in: 140...340) { Text("Card size") } minimumValueLabel: { Image(systemName: "photo").imageScale(.small).accessibilityLabel("Smaller cards") } maximumValueLabel: { Image(systemName: "photo").imageScale(.large).accessibilityLabel("Larger cards") }
                .labelsHidden().frame(width: 150).help("Card size")
        }
        .menuStyle(.button).buttonStyle(.borderless).tint(.primary).controlSize(.small)
        .padding(.horizontal, Metric.inset).frame(height: 38)
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct AssetCard: View {
    let model: ShellModel
    let asset: ShellAsset
    var size: CGFloat = 200
    /// Named under the card when the arrow before it doesn't lead to it.
    var source: String?
    var onPoint: () -> Void = {}
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var still
    private func caption(_ style: ToolStyle) -> Text {
        if let source { return Text("From \(source)") }
        return Text(verbatim: [style.name, asset.caption].compactMap(\.self).joined(separator: " · "))
    }
    var body: some View {
        let style = model.style(asset.tool), marked = model.marked == asset.id
        Button { model.open(asset.id) } label: {
            VStack(alignment: .leading, spacing: 9) {
                PlayingTile(model: model, asset: asset, style: style, size: size, plays: hovering)
                    .overlay { if marked { RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(style.ink, lineWidth: 2.5).padding(-4) } }
                    .shadow(color: .black.opacity(hovering ? 0.28 : 0.14), radius: hovering ? 14 : 6, y: hovering ? 7 : 3)
                HStack(spacing: 7) {
                    ToolMark(style: style, size: 20)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(asset.name).font(.body.weight(.semibold)).lineLimit(1)
                        caption(style).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    AssetBadges(asset: asset)
                }
            }
            .frame(width: size).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .scaleEffect(hovering && !still ? 1.015 : 1).moves(.snappy(duration: 0.18), value: hovering)
        .onHover { inside in
            hovering = inside
            if inside { model.pointed = true; model.marked = asset.id; onPoint() }
        }
        .help(asset.name)
        .accessibilityAddTraits(marked ? .isSelected : [])
        .contextMenu { AssetMenu(model: model, asset: asset) }
    }
}

/// An asset's picture that moves while `plays` is on. With Reduce Motion it stays still.
struct PlayingTile: View {
    let model: ShellModel
    let asset: ShellAsset
    let style: ToolStyle
    let size: CGFloat
    let plays: Bool
    @State private var play: CardPlay?
    @State private var began = Date.now
    @Environment(\.accessibilityReduceMotion) private var still
    private struct Wish: Hashable { let id: String; let plays: Bool }
    var body: some View {
        AssetTile(asset: asset, style: style, size: size)
            .overlay {
                if let play {
                    TimelineView(.animation(minimumInterval: min(play.pace, 0.1))) { time in
                        if let frame = play.frame(at: time.date.timeIntervalSince(began)) {
                            Image(decorative: frame, scale: 2).resizable().aspectRatio(contentMode: .fill)
                        }
                    }
                    .frame(width: size, height: size).clipShape(.rect(cornerRadius: min(size * 0.22, 12)))
                    .transition(.opacity)
                }
            }
            .moves(.easeOut(duration: 0.2), value: play != nil)
            .task(id: Wish(id: asset.id, plays: plays && !still)) {
                play = nil
                // A pointer that only passes over the board starts nothing.
                guard plays, !still, (try? await Task.sleep(for: .milliseconds(160))) != nil else { return }
                let made = await model.play(asset)
                guard !Task.isCancelled, let made, made.frames.count > 1 else { return }
                began = .now
                play = made
            }
    }
}

/// One asset, large, over the window. The arrow keys go on to the next, Return opens it.
struct QuickLook: View {
    let model: ShellModel
    let asset: ShellAsset
    @FocusState private var focused: Bool
    var body: some View {
        let style = model.style(asset.tool)
        GeometryReader { room in
            let side = max(120, min(room.size.width - 120, room.size.height - 190, 720))
            ZStack {
                Color.black.opacity(0.32).ignoresSafeArea().onTapGesture { model.quickLook = nil }.accessibilityHidden(true)
                VStack(spacing: 14) {
                    PlayingTile(model: model, asset: asset, style: style, size: side, plays: true).id(asset.id)
                    HStack(spacing: 10) {
                        ToolMark(style: style, size: 26)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(asset.name).font(.headline).lineLimit(1).truncationMode(.middle)
                            Text(verbatim: [style.name, asset.caption].compactMap(\.self).joined(separator: " · ")).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                        AssetBadges(asset: asset)
                        Spacer(minLength: 8)
                        Button("Previous Asset", systemImage: "chevron.left") { go(-1) }.labelStyle(.iconOnly).help("Previous Asset")
                        Button("Next Asset", systemImage: "chevron.right") { go(1) }.labelStyle(.iconOnly).help("Next Asset")
                        Button("Open") { open() }.buttonStyle(.borderedProminent).tint(style.fill)
                    }
                    .frame(width: side)
                }
                .padding(18)
                .glassEffect(.regular, in: .rect(cornerRadius: 26))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal).accessibilityLabel(asset.name)
        .focusable().focused($focused).focusEffectDisabled()
        .onAppear { focused = true }
        .onKeyPress(.space) { model.quickLook = nil; return .handled }
        .onKeyPress(.return) { open(); return .handled }
        .onKeyPress(keys: [.leftArrow, .upArrow]) { _ in go(-1); return .handled }
        .onKeyPress(keys: [.rightArrow, .downArrow]) { _ in go(1); return .handled }
        .onExitCommand { model.quickLook = nil }
        .transition(.opacity.combined(with: .scale(0.97)))
    }
    private func go(_ step: Int) {
        guard let next = model.neighbor(of: asset.id, step) else { return }
        model.pointed = false
        model.marked = next
        model.quickLook = next
    }
    private func open() { model.quickLook = nil; model.open(asset.id) }
}
