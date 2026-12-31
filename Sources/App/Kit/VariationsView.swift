import GTCore
import GTShell
import SwiftUI

/// The sheet with small pictures of an asset at other settings. The ones a person likes become new assets.
struct VariationsView: View {
    @Bindable var variations: VariationsSession
    @Environment(\.dismiss) private var dismiss
    @FocusState private var onGrid: Bool
    /// How many pictures fit beside each other, for the up and down arrows.
    @State private var columns = 1

    private static let tile: CGFloat = 132, gap: CGFloat = 14
    private var style: ToolStyle { variations.session.model.style(variations.asset.tool) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                controls.frame(width: 270)
                Divider()
                pictures.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            bar
        }
        // The smallest project window is 620 high.
        .frame(minWidth: 700, idealWidth: 900, maxWidth: 1600, minHeight: 440, idealHeight: 640, maxHeight: 1200)
        .presentationSizing(.fitted)
        .interactiveDismissDisabled(variations.isKeeping)
        .task { await variations.start(); onGrid = true }
        .onDisappear { Task { await variations.close() } }
    }

    // MARK: Settings

    private var controls: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Variations of \(variations.asset.name)").font(.title3.weight(.semibold)).lineLimit(2)
                Text("Keep the ones you like as new assets.").font(.callout).foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], 20).padding(.bottom, 6)
            Form {
                if !variations.settings.isEmpty {
                    Section { AxisFields(variations: variations, choice: $variations.first, isSecond: false) }
                    Section {
                        if let second = Binding($variations.second) {
                            AxisFields(variations: variations, choice: second, isSecond: true)
                        } else {
                            Button("Vary a Second Setting") {
                                let other = variations.settings.first { $0.name != variations.first.name }
                                variations.choose(other?.name, second: true)
                            }
                            .disabled(variations.settings.count < 2)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .onSubmit { variations.make() }
            HStack {
                if let count = variations.plannedCount { Text("\(count) pictures").font(.callout).foregroundStyle(.secondary) }
                Spacer()
                if variations.isMaking {
                    Button("Stop") { variations.stop() }
                } else {
                    Button("Make Pictures") { variations.make(); onGrid = true }.disabled(variations.settings.isEmpty || !variations.isStale && !hasGaps)
                }
            }
            .disabled(variations.isKeeping)
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
    }

    /// Pictures that were stopped can be asked for again.
    private var hasGaps: Bool { variations.cells.contains { if case .waiting = $0.picture { true } else { false } } }

    // MARK: Pictures

    private var pictures: some View {
        GeometryReader { room in
            ScrollViewReader { reader in
                ScrollView(variations.plan?.axes.count == 2 ? [.horizontal, .vertical] : .vertical) {
                    Group { if variations.plan?.axes.count == 2 { matrix } else { row(room.size.width) } }.padding(20)
                }
                .onChange(of: variations.cursor) { if let id = variations.cursor { reader.scrollTo(id) } }
            }
            .onChange(of: Wish(width: room.size.width, plan: variations.plan), initial: true) {
                columns = variations.plan.flatMap { $0.axes.count == 2 ? $0.axes[0].values.count : nil } ?? Self.fitting(room.size.width)
            }
        }
        .overlay { if variations.showsLarge, let id = variations.cursor, variations.cells.indices.contains(id) { large(variations.cells[id]) } }
        .focusable().focused($onGrid).focusEffectDisabled()
        .onKeyPress(.space) {
            guard variations.cursor != nil else { return .ignored }
            variations.showsLarge.toggle()
            return .handled
        }
        .onKeyPress(.return) {
            guard let id = variations.cursor else { return .ignored }
            variations.toggle(id)
            return .handled
        }
        .onKeyPress(.leftArrow) { move(.left) }
        .onKeyPress(.rightArrow) { move(.right) }
        .onKeyPress(.upArrow) { move(.up) }
        .onKeyPress(.downArrow) { move(.down) }
        .accessibilityElement(children: .contain).accessibilityLabel("Pictures of the variations")
    }

    private struct Wish: Equatable { let width: CGFloat; let plan: VariationPlan? }
    static func fitting(_ width: CGFloat) -> Int { max(1, Int((width - 40 + gap) / (tile + gap))) }

    private func move(_ way: VariationsSession.Move) -> KeyPress.Result {
        variations.move(way, columns: columns)
        if let id = variations.cursor, variations.cells.indices.contains(id) { AccessibilityNotification.Announcement(spoken(variations.cells[id])).post() }
        return .handled
    }

    private func row(_ width: CGFloat) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.tile), spacing: Self.gap), count: Self.fitting(width)), alignment: .leading, spacing: 18) {
            ForEach(variations.cells) { cell in
                VStack(spacing: 6) {
                    tile(cell)
                    if let axis = variations.plan?.axes.first, let value = cell.values[axis.setting.name] { Text(verbatim: VariationsSession.shown(value)).font(.callout.monospacedDigit()).lineLimit(1) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var matrix: some View {
        if let plan = variations.plan, plan.axes.count == 2 {
            let across = plan.axes[0], down = plan.axes[1]
            VStack(alignment: .leading, spacing: 10) {
                // Each value stands at its row or column. This says what they are.
                VStack(alignment: .leading, spacing: 2) {
                    Label(VariationsSession.label(across.setting), systemImage: "arrow.right")
                    Label(VariationsSession.label(down.setting), systemImage: "arrow.down")
                }
                .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                Grid(horizontalSpacing: Self.gap, verticalSpacing: Self.gap) {
                    GridRow {
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                        ForEach(across.values, id: \.self) { Text(verbatim: VariationsSession.shown($0)).font(.callout.monospacedDigit()).lineLimit(1) }
                    }
                    ForEach(Array(down.values.enumerated()), id: \.offset) { index, value in
                        GridRow {
                            Text(verbatim: VariationsSession.shown(value)).font(.callout.monospacedDigit()).lineLimit(2).frame(maxWidth: 90).gridColumnAlignment(.trailing)
                            ForEach(variations.cells.dropFirst(index * across.values.count).prefix(across.values.count)) { tile($0) }
                        }
                    }
                }
            }
            // The tiles say both values themselves.
            .accessibilityElement(children: .contain)
        }
    }

    private func tile(_ cell: VariationsSession.Cell) -> some View {
        let isSelected = variations.selection.contains(cell.id), isHere = variations.cursor == cell.id
        return Button { variations.toggle(cell.id); onGrid = true } label: {
            VariationTile(cell: cell, style: style, isWave: variations.asset.kind == "haptic")
                .frame(width: Self.tile, height: Self.tile)
                .clipShape(.rect(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
                .overlay(alignment: .bottomLeading) {
                    if cell.isOriginal { Text("Original").font(.caption.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 3).background(.regularMaterial, in: .capsule).padding(6) }
                }
                .overlay(alignment: .topTrailing) {
                    if isSelected { Image(systemName: "checkmark.circle.fill").font(.title2).symbolRenderingMode(.palette).foregroundStyle(.white, style.ink).padding(6) }
                }
                .overlay {
                    if isSelected || isHere { RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(isSelected ? style.ink : Color.secondary, lineWidth: isHere ? 2.5 : 1.5).padding(-4) }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain).id(cell.id)
        .help(help(cell))
        .accessibilityLabel(spoken(cell)).accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: "Show Large") { variations.cursor = cell.id; variations.showsLarge = true }
    }

    private func help(_ cell: VariationsSession.Cell) -> String {
        if case .failed(let why) = cell.picture { return why }
        return variations.plan.map { VariationsSession.words(cell.values, $0) } ?? ""
    }

    /// Both values, and whether there is a picture yet.
    private func spoken(_ cell: VariationsSession.Cell) -> String {
        var parts = [variations.plan.map { VariationsSession.words(cell.values, $0) } ?? ""]
        if cell.isOriginal { parts.append(String(localized: "Original")) }
        switch cell.picture {
        case .done: break
        case .failed(let why): parts.append(why)
        case .waiting, .working: parts.append(String(localized: "No picture yet"))
        }
        return parts.joined(separator: ", ")
    }

    private func large(_ cell: VariationsSession.Cell) -> some View {
        ZStack {
            Color.black.opacity(0.32).onTapGesture { variations.showsLarge = false }.accessibilityHidden(true)
            VStack(spacing: 12) {
                VariationTile(cell: cell, style: style, isWave: variations.asset.kind == "haptic").aspectRatio(1, contentMode: .fit).clipShape(.rect(cornerRadius: 12))
                HStack {
                    Text(verbatim: help(cell)).font(.headline).lineLimit(2)
                    Spacer(minLength: 8)
                    if cell.isOriginal { Text("Original").foregroundStyle(.secondary) } else {
                        Toggle("Keep This One", isOn: Binding(get: { variations.selection.contains(cell.id) }, set: { _ in variations.toggle(cell.id) })).toggleStyle(.checkbox)
                    }
                }
            }
            .frame(maxWidth: 480)
            .padding(18).background(.regularMaterial, in: .rect(cornerRadius: 22)).padding(20)
        }
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
    }

    // MARK: Buttons

    private var bar: some View {
        HStack(spacing: 10) {
            if variations.isMaking || variations.isKeeping { ProgressView().controlSize(.small).accessibilityLabel("Working") }
            if let problem = variations.problem {
                Label { Text(problem).lineLimit(3).textSelection(.enabled) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.failure) }.help(problem)
            }
            Spacer()
            Text("\(variations.selection.count) selected").foregroundStyle(.secondary).monospacedDigit()
            // Escape first closes the large picture.
            Button("Close", role: .cancel) { if variations.showsLarge { variations.showsLarge = false } else { dismiss() } }
                .keyboardShortcut(.cancelAction).disabled(variations.isKeeping)
            Button("Keep Selected") { Task { if await variations.keep() { dismiss() } } }
                .buttonStyle(.borderedProminent).disabled(variations.selection.isEmpty || variations.isKeeping)
                .help("Each one becomes a new asset. Undo takes them back one at a time.")
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }
}

/// One setting with its range, or with its choices.
private struct AxisFields: View {
    let variations: VariationsSession
    @Binding var choice: VariationsSession.Choice
    let isSecond: Bool

    private var picker: some View {
        Picker(isSecond ? "Second setting" : "Setting to vary", selection: Binding(get: { choice.name }, set: { variations.choose($0.isEmpty ? nil : $0, second: isSecond) })) {
            if isSecond { Text("None").tag("") }
            ForEach(variations.settings.filter { !isSecond || $0.name != variations.first.name }) { Text(verbatim: VariationsSession.label($0)).tag($0.name) }
        }
        .labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        let setting = variations.setting(choice.name)
        // The name of a setting is too long to stand beside a label here.
        VStack(alignment: .leading, spacing: 5) {
            Text(isSecond ? "Second setting" : "Setting to vary").accessibilityHidden(true)
            picker
        }
        if let setting, let range = setting.range {
            let limits = Text(verbatim: "\(range.lowerBound.formatted()) – \(range.upperBound.formatted())")
            TextField("Lowest value", text: $choice.from, prompt: limits)
            TextField("Highest value", text: $choice.to, prompt: limits)
            Stepper(value: $choice.steps, in: 2...(variations.second == nil ? VariationPlan.limit : 12)) {
                LabeledContent("Steps") { Text(choice.steps, format: .number).monospacedDigit() }
            }
        } else if let setting {
            DisclosureGroup {
                ForEach(setting.choices, id: \.self) { name in
                    Toggle(isOn: Binding(get: { choice.chosen.contains(name) }, set: { if $0 { choice.chosen.insert(name) } else { choice.chosen.remove(name) } })) {
                        Text(verbatim: VariationsSession.shown(.string(name)))
                    }
                }
            } label: { Text("\(choice.chosen.count) of \(setting.choices.count) choices") }
        }
        if let now = setting?.current {
            LabeledContent("Current value") { Text(verbatim: VariationsSession.shown(now)).foregroundStyle(.secondary) }
        }
    }
}

/// The picture, or what is there instead of it.
private struct VariationTile: View {
    let cell: VariationsSession.Cell
    let style: ToolStyle
    let isWave: Bool
    var body: some View {
        ZStack {
            Rectangle().fill(style.color.opacity(0.12))
            switch cell.picture {
            case .waiting: Image(systemName: style.symbol).font(.title).foregroundStyle(style.ink.opacity(0.4))
            case .working: ProgressView().controlSize(.small)
            case .done(let image):
                if isWave {
                    Image(decorative: image, scale: 2).renderingMode(.template).resizable().foregroundStyle(style.ink)
                } else {
                    Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill)
                }
            case .failed: Image(systemName: "exclamationmark.triangle.fill").font(.title2).foregroundStyle(Color.failure)
            }
        }
        .accessibilityHidden(true)
    }
}
