import GTCore
import SwiftUI

struct Workspace: View {
    let model: ShellModel
    var body: some View {
        if let asset = model.activeAsset {
            AssetPane(model: model, asset: asset)
        } else if model.assets.isEmpty {
            ContentUnavailableView {
                Label("Start with a picture", systemImage: "photo.badge.plus")
            } description: {
                Text("Drop a photo to make a material, or import files you already have.")
            } actions: {
                Button("Import…") { model.perform(.importFiles) }.buttonStyle(.glassProminent)
            }
        } else {
            AssetBoard(model: model)
        }
    }
}

/// One asset: its editor, or what is being made from it.
struct AssetPane: View {
    let model: ShellModel
    let asset: ShellAsset
    var body: some View {
        VStack(spacing: 0) {
            if asset.state != .current, !asset.needsPermission { StateBanner(model: model, asset: asset) }
            if asset.needsPermission {
                LinkNotice(model: model, asset: asset)
            } else if let tool = model.making[asset.id].map(model.style), let maker = model.maker(asset, tool) {
                MakerBar(model: model, asset: asset, tool: tool)
                maker.id("\(asset.id).\(tool.id)")
            } else if let editor = model.editor(asset) { editor.modifier(OneTurnLater(name: asset.name, waits: model.ownInspector.contains(asset.kind))).id(asset.id).modifier(OwnRoom(columns: model.ownInspector.contains(asset.kind))).modifier(WindowTitle(model: model, own: model.apart.contains(asset.id) ? asset : nil)) } else { AssetViewer(asset: asset, style: model.style(asset.tool)) }
        }
    }
}

/// Laying out a studio for the first time takes a moment. The tab and the title come first, so the window answers the click at once.
struct OneTurnLater: ViewModifier {
    let name: String
    let waits: Bool
    @State private var isReady = false
    func body(content: Content) -> some View {
        if isReady || !waits { content } else {
            ProgressView().controlSize(.small).accessibilityLabel("Opening \(name)").frame(maxWidth: .infinity, maxHeight: .infinity)
                .task {
                    // Long enough for the window to draw. When the tab closes before that, there is nothing left to build.
                    do { try await Task.sleep(for: .milliseconds(30)); isReady = true } catch {}
                }
        }
    }
}

/// A studio brings columns of its own. Their smallest widths must not reach the window's columns: the two kept moving each other
/// within one layout pass, and the window stood still for up to twenty seconds. The window's sidebar leaves them
/// the room they need, see ShellWindow. While our inspector still closes there is less, and a studio must not notice: when its columns
/// get far less than they ask for, they never settle, and AppKit ends the app.
struct OwnRoom: ViewModifier {
    /// What the widest studio asks for: Neural Motion Studio.
    static let least: CGFloat = 760
    let columns: Bool
    func body(content: Content) -> some View {
        if columns { GeometryReader { room in content.frame(width: max(Self.least, room.size.width), height: room.size.height, alignment: .topLeading) } } else { content }
    }
}

/// In place of the editor, until a person on this Mac has looked at where the link leads.
private struct LinkNotice: View {
    let model: ShellModel
    let asset: ShellAsset
    var body: some View {
        ContentUnavailableView {
            Label("This file is outside the project", systemImage: "hand.raised")
        } description: {
            Text("The project names this file, but nobody on this Mac has allowed the project to read it. Allow it only if you know the file.")
            Text(verbatim: asset.link?.path ?? "").font(.callout.monospaced()).textSelection(.enabled)
        } actions: {
            Button("Allow…") { model.perform(.allowLink(asset.id)) }.buttonStyle(.borderedProminent)
        }
    }
}

/// The content of an asset's own window. It has the asset's name, its editor and its inspector, and nothing of the project around it.
public struct AssetWindowView: View {
    let model: ShellModel
    let id: String
    public init(model: ShellModel, id: String) { self.model = model; self.id = id }

    /// Below this, the columns of a studio's editor don't fit.
    static let smallest = CGSize(width: 800, height: 560)

    public var body: some View {
        let isHere = model.apart.contains(id), asset = isHere ? model.asset(id) : nil
        // A studio's editor brings its own inspector and its own button for it.
        let hasInspector = asset.map { !model.ownInspector.contains($0.kind) } ?? false
        ZStack { if let asset { AssetPane(model: model, asset: asset) } }
            .frame(minWidth: Self.smallest.width, maxWidth: .infinity, minHeight: Self.smallest.height, maxHeight: .infinity)
            .modifier(WindowTitle(model: model, own: asset))
            .toolbar {
                ToolbarItem {
                    Button("Move Back to Project Window", systemImage: "rectangle.topthird.inset.filled") { model.moveBack(id) }
                        .disabled(!model.mayMove(id)).help("Move Back to Project Window")
                }
                if hasInspector {
                    ToolbarItem { Button("Inspector", systemImage: "sidebar.trailing") { model.inspector(of: id).wrappedValue.toggle() }.help("Show or hide the inspector") }
                }
            }
            .inspector(isPresented: hasInspector ? model.inspector(of: id) : .constant(false)) {
                AssetInspector(model: model, asset: asset).inspectorColumnWidth(min: 250, ideal: 280, max: 380)
            }
            .tint(asset.map { model.style(model.making[id] ?? $0.tool).color })
    }
}

struct MakerBar: View {
    let model: ShellModel
    let asset: ShellAsset
    let tool: ToolStyle
    var body: some View {
        HStack(spacing: 10) {
            Button("Back to \(asset.name)", systemImage: "chevron.left") { model.making[asset.id] = nil }.tint(.primary)
                .help("Back to \(asset.name)")
            Spacer(minLength: 0)
            ToolMark(style: tool, size: 18)
            Text("New \(tool.name) from \(asset.name)").font(.callout.weight(.semibold)).help("New \(tool.name) from \(asset.name)")
            Spacer(minLength: 0)
        }
        .lineLimit(1).truncationMode(.middle)
        .controlSize(.small)
        .padding(.horizontal, Metric.inset).padding(.vertical, 8)
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct StateBanner: View {
    let model: ShellModel
    let asset: ShellAsset
    var body: some View {
        HStack(spacing: 10) {
            StateBadge(state: asset.state)
            text.font(.callout)
            Spacer()
            switch asset.state {
            case .outOfDate: Button("Rebuild") { model.perform(.rebuild(asset.id)) }
            case .changedOutside: Button("Reload") { model.perform(.acceptChange(asset.id)) }
            default: Button("Remove") { model.perform(.remove(asset.id)) }.help("The project forgets it. Undo brings it back.")
            }
        }
        .tint(.primary)
        .controlSize(.small)
        .padding(.horizontal, Metric.inset).padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }
    private var text: Text {
        switch asset.state {
        case .outOfDate:
            Text("\(asset.sources.compactMap { model.asset($0) }.map { "\($0.name) (\(model.style($0.tool).name))" }.formatted()) changed after this was made.")
        case .changedOutside: Text("Another app changed this file.")
        default: asset.link == nil ? Text("The file is missing from the project folder.") : Text("The linked file is not where it was.")
        }
    }
}

struct AssetViewer: View {
    let asset: ShellAsset
    let style: ToolStyle
    var body: some View {
        GeometryReader { box in
            let side = min(box.size.width, box.size.height) - 64
            AssetTile(asset: asset, style: style, size: max(side, 80))
                .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.quinary)
        .accessibilityElement().accessibilityLabel(asset.name).accessibilityAddTraits(.isImage)
    }
}

struct AssetInspector: View {
    let model: ShellModel
    /// The one in front of the project's window when there is none here.
    var asset: ShellAsset?
    var body: some View {
        if let asset = asset ?? model.activeAsset {
            let style = model.style(asset.tool)
            Form {
                Section {
                    HStack(spacing: 11) {
                        AssetTile(asset: asset, style: style, size: 46)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(asset.name).font(.headline).lineLimit(3).truncationMode(.middle).help(asset.name)
                            Text(style.name).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                let makers = model.makers(asset)
                if !makers.isEmpty, model.making[asset.id] == nil {
                    Section("Make from this") {
                        ForEach(makers, id: \.self) { tool in
                            Button { model.making[asset.id] = tool.id } label: {
                                HStack(spacing: 8) {
                                    ToolMark(style: tool, size: 22)
                                    Text(tool.name)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if model.making[asset.id] == nil { model.settings(asset) }
                if !asset.facts.isEmpty {
                    Section("Details") {
                        ForEach(asset.facts, id: \.self) { LabeledContent($0.label, value: $0.value).monospacedDigit() }
                    }
                }
                if let link = asset.link { file(link, asset) }
                let uses = model.assets.filter { $0.sources.contains(asset.id) }
                if !asset.sources.isEmpty { made(asset) }
                if !uses.isEmpty { Section("Used by") { ForEach(uses) { row($0) } } }
                if let origin = asset.origin { OriginSection(origin: origin).id(asset.id) }
            }
            .formStyle(.grouped).roomForScrollBar()
        } else {
            let stale = model.assets.filter { $0.state != .current }
            Form {
                Section("Project") {
                    if model.assets.isEmpty { Text("No assets yet").foregroundStyle(.secondary) }
                    ForEach(model.usedTools, id: \.self) { tool in
                        let on = model.boardTool == tool.id
                        Button { model.boardTool = on ? nil : tool.id } label: {
                            LabeledContent { Text(model.assets.count { $0.tool == tool.id }, format: .number).monospacedDigit() } label: {
                                HStack(spacing: 8) { ToolMark(style: tool, size: 18); Text(tool.name).fontWeight(on ? .semibold : .regular) }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(on ? tool.color.opacity(0.16) : nil)
                        .help(on ? "Show every tool on the board" : "Show only this tool on the board")
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                if !stale.isEmpty {
                    Section("Needs attention") {
                        ForEach(stale) { row($0) }
                        if stale.contains(where: { $0.state == .outOfDate }) { Button("Rebuild All…") { model.perform(.rebuildAll) }.tint(.primary) }
                    }
                }
            }
            .formStyle(.grouped).roomForScrollBar()
        }
    }
    /// The sources. One that is gone stays in the list, because the asset can't be made again without it.
    private func made(_ asset: ShellAsset) -> some View {
        Section("Made from") {
            ForEach(asset.sources, id: \.self) { id in
                let role = asset.origin?.roles[id]
                if let source = model.asset(id) { row(source, role: asset.sources.count > 1 ? role : nil) } else {
                    LabeledContent { Text("Not in the project any more").foregroundStyle(.secondary) } label: { Text(role ?? String(localized: "Source asset")) }
                }
            }
        }
    }
    private func file(_ link: ShellAsset.Link, _ asset: ShellAsset) -> some View {
        Section("Linked file") {
            Text(verbatim: link.path).font(.callout).textSelection(.enabled).help("It stays outside the project folder. The project reads it and never changes it.")
            if link.isAllowed {
                Button("Show in Finder") { model.perform(.showInFinder(asset.id)) }.disabled(asset.state == .missing).tint(.primary)
            } else {
                Button("Allow…") { model.perform(.allowLink(asset.id)) }.tint(.primary)
            }
        }
    }
    private func row(_ item: ShellAsset, role: String? = nil) -> some View {
        Button { model.open(item.id) } label: {
            HStack(spacing: 8) {
                AssetTile(asset: item, style: model.style(item.tool), size: 22)
                VStack(alignment: .leading, spacing: 0) {
                    Text(item.name).lineLimit(1).truncationMode(.middle).help(item.name)
                    if let role { Text(role).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer()
                AssetBadges(asset: item)
                Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// How the asset was made: in words first, then the command, and every setting for those who want to look.
private struct OriginSection: View {
    let origin: ShellAsset.Origin
    @State private var open = false
    var body: some View {
        Section("Origin") {
            if !origin.summary.isEmpty { Text(verbatim: origin.summary) }
            LabeledContent("Command") { Text(verbatim: origin.command).font(.callout.monospaced()).textSelection(.enabled) }
            if !origin.settings.isEmpty {
                DisclosureGroup("Settings", isExpanded: $open) {
                    ForEach(origin.settings, id: \.self) { setting in
                        LabeledContent(setting.label) { Text(verbatim: setting.value).lineLimit(3).truncationMode(.middle).textSelection(.enabled).help(setting.value) }.monospacedDigit()
                    }
                }
            }
        }
    }
}

extension View {
    /// People who use a mouse have scroll bars that are always there. They would cover the right edge of the cards.
    @ViewBuilder func roomForScrollBar() -> some View {
        if NSScroller.preferredScrollerStyle == .legacy { contentMargins(.trailing, 22, for: .scrollContent) } else { self }
    }
}
