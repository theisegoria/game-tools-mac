import GTCore
import GTShell
import SwiftUI

/// The sheet made from a command's inputs.
struct CommandForm: View {
    @Bindable var form: CommandFormModel
    @Environment(\.dismiss) private var dismiss
    @State private var above = false
    @State private var below = false
    @FocusState private var cursor: String?
    @AccessibilityFocusState private var spoken: String?

    // The smallest project window is 620 high.
    var body: some View { AsHighAsNeeded(limit: 560) { content }.frame(width: 540) }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(form.title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                Text(verbatim: form.command.name).font(.callout.monospaced()).foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], 20).padding(.bottom, 6)
            ScrollViewReader { reader in
                Form {
                    if !form.command.input.fields.isEmpty {
                        Section { ForEach(form.command.input.fields, id: \.self) { FieldRow(form: form, field: $0, cursor: $cursor, spoken: $spoken).id($0.name) } }
                    }
                    if let answer = form.answer { result(answer).id(Self.answer) }
                }
                .formStyle(.grouped)
                .onScrollGeometryChange(for: Bool.self) { $0.visibleRect.minY > 8 } action: { above = $1 }
                .onScrollGeometryChange(for: Bool.self) { $0.visibleRect.maxY < $0.contentSize.height - 8 } action: { below = $1 }
                .overlay(alignment: .top) { if above { Self.more.rotationEffect(.degrees(180)) } }
                .overlay(alignment: .bottom) { if below { Self.more } }
                // In a long form the answer is out of sight.
                .onChange(of: form.answer != nil) { if form.answer != nil, !form.command.input.fields.isEmpty { reader.scrollTo(Self.answer, anchor: .top) } }
                // Menus and buttons only take the cursor when the person navigates with the keyboard. So the form scrolls there as well.
                .onChange(of: form.stop) {
                    guard let field = form.stop?.field else { return }
                    reader.scrollTo(field, anchor: .center)
                    cursor = field; spoken = field
                }
            }
            outcome
            HStack {
                if form.isBusy { ProgressView().controlSize(.small).accessibilityLabel("Working") }
                Spacer()
                Button("Close", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if !form.isRead {
                    Button("Check") { Task { await form.check() } }.help("Checks everything and changes nothing")
                }
                Button(form.isRead ? "Show" : "Run") { Task { if await form.run() { dismiss() } } }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
            .disabled(form.isBusy)
            .padding(20)
        }
        // A command with nothing to fill in only shows its answer.
        .task { if form.isRead, form.command.input.fields.isEmpty { await form.run() } }
    }

    private static let answer = "answer"

    /// The rows fade out where the form goes on.
    private static var more: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, Color(nsColor: .windowBackgroundColor)], startPoint: .top, endPoint: .bottom).frame(height: 28)
            Divider()
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    /// Beside the buttons, so it is in sight wherever the form is scrolled to.
    @ViewBuilder private var outcome: some View {
        if case .job(.gpu) = form.command.effect { TrainingNote(form.session.model.trainingWarning).padding(.horizontal, 20).padding(.top, 12) }
        Group {
            // A field says itself what is wrong with it.
            if let problem = form.problem, form.faults.isEmpty {
                Label { Text(problem).lineLimit(6).textSelection(.enabled) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.failure) }
                    .help(problem)
            } else if form.wasCheck, form.answer != nil {
                Label("This would work. Nothing was changed.", systemImage: "checkmark.circle")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 20).padding(.top, 12)
    }

    private func result(_ answer: CommandAnswer) -> some View {
        Section {
            ForEach(answer.warnings, id: \.self) { warning in
                Label { Text(warning).textSelection(.enabled) } icon: { Image(systemName: "exclamationmark.circle").foregroundStyle(Color.attention) }
            }
            if let picture = form.picture {
                AsyncImage(url: picture) { $0.resizable().aspectRatio(contentMode: .fit) } placeholder: { ProgressView() }
                    .frame(maxWidth: .infinity, maxHeight: 280).accessibilityLabel("Picture")
            }
            ForEach(CommandFormModel.credits(answer.result), id: \.self) {
                Text(verbatim: $0).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            ForEach(Array(CommandFormModel.rows(answer.result, name: form.session.name).enumerated()), id: \.offset) { _, row in
                LabeledContent(row.0) { Text(verbatim: row.1).textSelection(.enabled) }
            }
        } header: { Text("Answer") }
    }
}

/// Takes the height its content wants, up to a limit. The sheet grows with an answer, and past the limit the form scrolls.
private struct AsHighAsNeeded: Layout {
    let limit: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: min(size.height, limit))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

private struct FieldRow: View {
    @Bindable var form: CommandFormModel
    let field: Field
    let cursor: FocusState<String?>.Binding
    let spoken: AccessibilityFocusState<String?>.Binding

    private var fault: String? { form.faults[field.name] }
    private var text: Binding<String> { Binding(get: { form.text[field.name] ?? "" }, set: { form.text[field.name] = $0 }) }
    private var name: String { CommandFormModel.label(field) }
    private var prompt: Text? {
        // A job's number may be up to a billion. That is no hint.
        if let range = field.range, range.upperBound < 1_000_000 {
            return Text(verbatim: "\(range.lowerBound.formatted()) – \(range.upperBound.formatted())")
        }
        return field.required ? Text("Needed") : Text("Optional")
    }

    var body: some View {
        // Below the control the help has the whole width.
        VStack(alignment: .leading, spacing: 3) {
            control.help(tr(field.summary)).accessibilityLabel(name).accessibilityHint([fault, tr(field.summary)].compactMap(\.self).joined(separator: " "))
                .focused(cursor, equals: field.name).accessibilityFocused(spoken, equals: field.name)
            if let fault {
                Label { Text(fault) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.failure) }
                    .font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
            }
            if let help = CommandFormModel.help(field) {
                Text(help).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder private var control: some View {
        switch field.kind {
        case .bool:
            if let untouched = CommandFormModel.untouched(field) {
                Toggle(name, isOn: Binding(get: { form.flags[field.name] ?? untouched }, set: { form.flags[field.name] = $0 }))
            } else {
                Picker(name, selection: Binding(get: { form.flags[field.name] }, set: { form.flags[field.name] = $0 })) {
                    Text("Not set").tag(Bool?.none)
                    Text("Yes").tag(Bool?.some(true))
                    Text("No").tag(Bool?.some(false))
                }
            }
        case .choice(let all):
            Picker(name, selection: text) {
                if !field.required, field.defaultValue == nil { Text(verbatim: CommandFormModel.unset(field)).tag("") }
                ForEach(all, id: \.self) { Text(verbatim: CommandFormModel.shown($0)).tag($0) }
            }
        case .asset:
            Picker(name, selection: text) {
                Text(verbatim: field.required ? String(localized: "Choose…") : CommandFormModel.unset(field)).tag("")
                ForEach(form.session.model.assets) { asset in
                    Text(verbatim: "\(asset.name) · \(form.session.model.style(asset.tool).name)").tag(asset.id)
                }
            }
        case .inputPath:
            LabeledContent(name) {
                HStack(spacing: 6) {
                    if !text.wrappedValue.isEmpty {
                        Text(verbatim: URL(filePath: text.wrappedValue).lastPathComponent)
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).help(text.wrappedValue)
                    }
                    Button("Choose…") {
                        Task { if let url = await FilePanels.inputPath(tr(field.summary)) { form.text[field.name] = url.path(percentEncoded: false) } }
                    }
                    .accessibilityLabel("Choose a file for \(name)")
                    if !text.wrappedValue.isEmpty, !field.required {
                        Button("Clear", systemImage: "xmark.circle.fill") { form.text[field.name] = nil }.labelStyle(.iconOnly).buttonStyle(.plain)
                            .frame(width: 22, height: 22).contentShape(.rect).help("Clear")
                    }
                }
            }
        case .object:
            TextField(name, text: text, prompt: Text(verbatim: "{}"), axis: .vertical).font(.callout.monospaced()).lineLimit(2...6)
        case .list:
            TextField(name, text: text, prompt: Text("Names, with commas between them"))
        case .string, .int, .number, .outputPath:
            TextField(name, text: text, prompt: prompt)
        }
    }
}
