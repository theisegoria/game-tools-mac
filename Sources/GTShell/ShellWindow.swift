import GTCore
import SwiftUI

public struct ShellWindow: View {
    @Bindable var model: ShellModel
    @State private var columns = NavigationSplitViewVisibility.automatic
    @State private var width: CGFloat = 980
    /// The widest studio needs this much. Its columns can't ask the window for it, see OwnRoom, so the sidebar stops where that begins.
    private var sidebar: CGFloat { model.editorHasInspector ? min(320, max(210, width - OwnRoom.least - 10)) : 320 }
    public init(model: ShellModel) { self.model = model }

    public var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            ProjectSidebar(model: model).navigationSplitViewColumnWidth(min: 210, ideal: 210, max: sidebar)
        } detail: {
            VStack(spacing: 0) {
                if !model.tabs.isEmpty { TabStrip(model: model) }
                Workspace(model: model).frame(maxWidth: .infinity, maxHeight: .infinity)
                ActivityBar(model: model)
            }
            .modifier(WindowTitle(model: model))
            .toolbar { toolbar }
            .inspector(isPresented: $model.inspectorIsOpen) {
                AssetInspector(model: model).inspectorColumnWidth(min: 250, ideal: 280, max: 380)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .tint(model.tint)
        // The search field may be in a hidden sidebar.
        .onChange(of: model.searches) { if columns == .detailOnly { columns = .all } }
        .overlay { if model.showCommands { CommandPalette(model: model) } }
        .overlay { if !model.showCommands, let asset = model.asset(model.quickLook) { QuickLook(model: model, asset: asset) } }
        .overlay { CompareOverlay(model: model) }
        .moves(.snappy(duration: 0.22), value: model.showCommands)
        .moves(.snappy(duration: 0.2), value: model.quickLook == nil)
        .frame(minWidth: 980, minHeight: 620)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button("Undo", systemImage: "arrow.uturn.backward") { model.perform(.undo) }
                .disabled(model.undoName == nil).help(model.undoName.map { Text("Undo \($0)") } ?? Text("Nothing to undo"))
            Button("Redo", systemImage: "arrow.uturn.forward") { model.perform(.redo) }
                .disabled(model.redoName == nil).help(model.redoName.map { Text("Redo \($0)") } ?? Text("Nothing to redo"))
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            // Command-K is in the menu, where people look for it.
            Button("Commands", systemImage: "command") { model.showCommands.toggle() }.help("Search every command (⌘K)")
        }
        ToolbarSpacer(.fixed)
        ToolbarItemGroup {
            Button("Import", systemImage: "square.and.arrow.down") { model.perform(.importFiles) }.help("Import files into the project")
            Button("Export", systemImage: "square.and.arrow.up") { model.perform(.export) }.help("Export for an engine")
        }
        // A studio's editor brings its own inspector and its own button for it.
        if !model.editorHasInspector {
            ToolbarSpacer(.fixed)
            ToolbarItem {
                Button("Inspector", systemImage: "sidebar.trailing") { model.showInspector.toggle() }.help("Show or hide the inspector")
            }
        }
    }
}

/// The project's name, and what is in front. A studio sets a title of its own, so its place in the window needs this again.
struct WindowTitle: ViewModifier {
    let model: ShellModel
    /// The one asset of a window of its own. There its name comes first.
    var own: ShellAsset?
    func body(content: Content) -> some View {
        content.navigationTitle(own?.name ?? model.projectName).navigationSubtitle(own == nil ? subtitle : Text(verbatim: model.projectName))
    }
    private var subtitle: Text {
        if let asset = model.activeAsset { return Text(verbatim: "\(asset.name) · \(model.style(asset.tool).name)") }
        return Text("\(model.assets.count) assets")
    }
}

extension ShellModel {
    /// Tools with something in the project, also one this app doesn't have.
    var usedTools: [ToolStyle] {
        let used = Set(assets.map(\.tool))
        return tools.filter { used.contains($0.id) } + used.subtracting(tools.map(\.id)).sorted().map(style)
    }

    /// Shows the open asset this many tabs on, and goes round at the ends. With the whole project in front, it starts at an end.
    public func showTab(_ step: Int) {
        guard !tabs.isEmpty else { return }
        let now = active.flatMap(tabs.firstIndex) ?? (step > 0 ? -1 : tabs.count)
        active = tabs[((now + step) % tabs.count + tabs.count) % tabs.count]
    }
}

struct ProjectSidebar: View {
    @Bindable var model: ShellModel
    @FocusState private var searching: Bool

    private var groups: [(ToolStyle, [ShellAsset])] {
        let found = model.assets.filter { model.search.isEmpty || $0.name.localizedStandardContains(model.search) }
        return model.usedTools.compactMap { tool in
            let items = found.filter { $0.tool == tool.id }
            return items.isEmpty ? nil : (tool, items)
        }
    }

    /// Enough assets of the same tools that headings help.
    private var isLong: Bool { model.assets.count > 2 * model.usedTools.count }

    private func row(_ asset: ShellAsset, _ tool: ToolStyle, named: Bool = false) -> some View {
        HStack(spacing: 9) {
            AssetTile(asset: asset, style: tool, size: named ? 30 : 26)
            VStack(alignment: .leading, spacing: 0) {
                Text(asset.name).lineLimit(1).truncationMode(.middle).help(asset.name)
                if named { Text(tool.name).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 4)
            AssetBadges(asset: asset)
        }
        .padding(.vertical, named ? 2 : 0)
        .tag(asset.id)
        .accessibilityElement(children: .combine)
        .contextMenu { AssetMenu(model: model, asset: asset) }
    }

    var body: some View {
        let groups = groups
        List(selection: Binding(get: { model.active ?? "" }, set: { id in
            if let id, !id.isEmpty { model.open(id) } else { model.active = nil }
        })) {
            Label("All assets", systemImage: "square.grid.2x2").tag("")
            if isLong {
                ForEach(groups, id: \.0) { tool, items in
                    Section(tool.name) { ForEach(items) { row($0, tool) } }
                }
            } else {
                // A heading over each single asset would say more than the assets.
                Section("Assets") { ForEach(groups, id: \.0) { tool, items in ForEach(items) { row($0, tool, named: true) } } }
            }
        }
        .listStyle(.sidebar)
        .overlay { if groups.isEmpty, !model.search.isEmpty { ContentUnavailableView.search(text: model.search) } }
        .searchable(text: $model.search, placement: .sidebar, prompt: "Find an asset")
        .searchFocused($searching)
        .onChange(of: model.searches) { searching = true }
    }
}

struct AssetMenu: View {
    let model: ShellModel
    let asset: ShellAsset
    var body: some View {
        Button("Open") { model.open(asset.id) }
        if !model.apart.contains(asset.id) { Button("Quick Look") { model.quickLook = asset.id } }
        if model.apart.contains(asset.id) {
            Button("Move Back to Project Window") { model.moveBack(asset.id) }.disabled(!model.mayMove(asset.id))
        } else {
            Button("Open in New Window") { model.openInWindow(asset.id) }.disabled(!model.mayMove(asset.id))
        }
        // Shown over the project window.
        if !model.apart.contains(asset.id) { CompareMenu(model: model, asset: asset) }
        if model.canVary(asset) { Button("Make Variations…") { model.perform(.makeVariations(asset.id)) } }
        if asset.link == nil { Button("Versions…") { model.perform(.showVersions(asset.id)) }.disabled(asset.state == .missing) }
        if asset.needsPermission { Button("Allow…") { model.perform(.allowLink(asset.id)) } }
        if asset.state == .outOfDate { Button("Rebuild") { model.perform(.rebuild(asset.id)) } }
        if asset.state == .changedOutside { Button("Reload") { model.perform(.acceptChange(asset.id)) } }
        if model.forGames.contains(asset.kind) { Button("Send to Game") { model.perform(.sendToGame(asset.id)) }.disabled(asset.state == .missing) }
        Divider()
        Button("Rename…") { model.perform(.rename(asset.id)) }
        Button("Show in Finder") { model.perform(.showInFinder(asset.id)) }.disabled(asset.state == .missing && !asset.needsPermission)
        Divider()
        Button("Remove", role: .destructive) { model.perform(.remove(asset.id)) }
    }
}

/// Everything a row or card marks an asset with: that it is a link, and what is wrong with it.
struct AssetBadges: View {
    let asset: ShellAsset
    @Environment(\.backgroundProminence) private var prominence
    var body: some View {
        HStack(spacing: 4) {
            if asset.link != nil {
                Image(systemName: "link").font(.caption.weight(.semibold)).foregroundStyle(prominence == .increased ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                    .help("A file outside the project").accessibilityLabel("A file outside the project")
            }
            if asset.needsPermission { StateBadge.icon("hand.raised.fill", .attention, "Not allowed yet", prominence) } else { StateBadge(state: asset.state) }
        }
    }
}

struct StateBadge: View {
    let state: AssetState
    @Environment(\.backgroundProminence) private var prominence
    var body: some View {
        switch state {
        case .current: EmptyView()
        case .outOfDate: Self.icon("clock.arrow.trianglehead.counterclockwise.rotate.90", .attention, "Out of date", prominence)
        case .changedOutside: Self.icon("pencil.and.outline", .attention, "Changed in another app", prominence)
        case .missing: Self.icon("exclamationmark.triangle.fill", .failure, "File missing", prominence)
        }
    }
    static func icon(_ name: String, _ color: Color, _ label: LocalizedStringKey, _ prominence: BackgroundProminence) -> some View {
        Image(systemName: name).font(.caption.weight(.semibold)).foregroundStyle(prominence == .increased ? .white : color).help(label).accessibilityLabel(label)
    }
}

/// A small cross with a full-size click target. A tab with unsaved edits has a dot there until the pointer is on it.
private struct CloseMark: LabelStyle {
    let dot: Bool
    func makeBody(configuration: Configuration) -> some View { Mark(icon: configuration.icon, dot: dot) }

    private struct Mark<Icon: View>: View {
        let icon: Icon
        let dot: Bool
        @State private var hovering = false
        var body: some View {
            Group { if dot, !hovering { Circle().frame(width: 8, height: 8) } else { icon.font(.system(size: 9, weight: .bold)) } }
                .frame(width: 22, height: 22).contentShape(.rect).onHover { hovering = $0 }
        }
    }
}

struct TabStrip: View {
    let model: ShellModel
    @State private var overflows = false
    var body: some View {
        HStack(spacing: 0) {
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(model.tabs, id: \.self) { id in
                            if let asset = model.asset(id) { tab(asset) }
                        }
                    }
                    .padding(.horizontal, Metric.gap).padding(.vertical, 6)
                }
                .scrollIndicators(.never)
                .onScrollGeometryChange(for: CGSize.self) { CGSize(width: $0.contentSize.width, height: $0.containerSize.width) } action: { _, now in
                    overflows = now.width > now.height + 1
                    show(reader)
                }
                .onChange(of: model.active, initial: true) { show(reader) }
            }
            if overflows { all }
            if model.editorHasInspector { details }
        }
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain).accessibilityLabel(Text("Open tabs"))
    }

    /// After the layout, because a tab that was just opened has no place before it.
    private func show(_ reader: ScrollViewProxy) {
        Task { if let id = model.active { reader.scrollTo(id) } }
    }

    /// A mouse can't scroll sideways, so every tab is here too.
    private var all: some View {
        Menu {
            Picker("Open tabs", selection: Binding(get: { model.active ?? "" }, set: { model.active = $0 })) {
                ForEach(model.tabs.compactMap(model.asset)) { Text(verbatim: "\($0.name) · \(model.style($0.tool).name)").tag($0.id) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            Label("Open tabs", systemImage: "chevron.down").labelStyle(.iconOnly).frame(width: 28, height: 28).contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize().tint(.primary)
        .help("Open tabs").padding(.trailing, 6)
    }

    /// The state, origin and links of the asset in front. Elsewhere the window's inspector shows them.
    private var details: some View {
        @Bindable var model = model
        return Button("Details", systemImage: "info.circle") { model.showDetails.toggle() }
            .labelStyle(.iconOnly).buttonStyle(.borderless).tint(.primary).frame(width: 28, height: 28).contentShape(.rect)
            .help("Where this asset comes from and what uses it").padding(.trailing, 8)
            .popover(isPresented: $model.showDetails, arrowEdge: .bottom) { AssetInspector(model: model).frame(width: 340, height: 420) }
    }

    private func tab(_ asset: ShellAsset) -> some View {
        let on = model.active == asset.id, style = model.style(asset.tool)
        return HStack(spacing: 1) {
            Button { model.active = asset.id } label: {
                HStack(spacing: 7) {
                    ToolMark(style: style, size: 16)
                    AtMost(200) { Text(asset.name).font(.callout.weight(on ? .semibold : .regular)).lineLimit(1).truncationMode(.middle) }
                }
                .contentShape(.rect)
            }
            .help(asset.name)
            .accessibilityValue(model.unsaved.contains(asset.id) ? Text("Unsaved edits") : Text(verbatim: ""))
            .accessibilityAddTraits(on ? .isSelected : [])
            Button("Close \(asset.name)", systemImage: "xmark") { model.close(asset.id) }
                .labelStyle(CloseMark(dot: model.unsaved.contains(asset.id))).foregroundStyle(.secondary)
                .help(model.unsaved.contains(asset.id) ? "Close \(asset.name), which has unsaved edits" : "Close \(asset.name)")
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Close") { model.close(asset.id) }
            Button("Close Others") { model.closeOthers(asset.id) }.disabled(model.tabs.count < 2)
            Divider()
            AssetMenu(model: model, asset: asset)
        }
        .padding(.leading, 7).padding(.trailing, 4).frame(height: 28)
        .background(on ? AnyShapeStyle(style.color.opacity(0.18)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 9))
        .foregroundStyle(on ? .primary : .secondary)
    }
}
