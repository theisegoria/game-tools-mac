import AppKit
import GTCore
import GTShell
import SwiftUI

/// The menus. Tool menus come from the command list, so they never fall behind it.
public struct AppCommands: Commands {
    let state: AppState
    @FocusedValue(ProjectSession.self) private var session
    @Environment(\.openWindow) private var openWindow
    public init(state: AppState) { self.state = state }

    public var body: some Commands {
        // The menus exist before any window, also when a folder from outside starts the app.
        let _ = state.connect(openWindow)
        // Behind a form, a question or a studio's sheet nothing opens, closes or changes places.
        let covered = session?.isCovered ?? true
        CommandGroup(replacing: .newItem) {
            Button("New Project…") { state.newProject() }.keyboardShortcut("n")
            Button("Open Project…") { state.openProject() }.keyboardShortcut("o")
            Menu("Open Recent") {
                ForEach(state.recents, id: \.self) { path in
                    let url = URL(filePath: path, directoryHint: .isDirectory)
                    Button(url.lastPathComponent) { state.open(url) }
                }
                Divider()
                Button("Clear Menu") { state.clearRecents() }.disabled(state.recents.isEmpty)
            }
            Divider()
            let front = session?.frontID
            if let session, let front, session.model.apart.contains(front) {
                Button("Move Back to Project Window") { session.model.moveBack(front) }.disabled(!session.mayMove(front))
            } else {
                Button("Open in New Window") { if let front { session?.model.openInWindow(front) } }.disabled(front.map { session?.mayMove($0) != true } ?? true)
            }
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { session?.saveFront() }.keyboardShortcut("s").disabled(session?.canSave != true)
            Button("Save All") { Task { await session?.saveAll() } }.keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(session?.hasUnsaved != true)
            Divider()
            // An asset's own window closes as a whole, with the same question.
            if let session, session.frontPlace == .project, let asset = session.model.asset(session.model.active) {
                Button("Close \(asset.name)") { session.closeFront() }.keyboardShortcut("w").disabled(covered)
                Button("Close Window") { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut("w", modifiers: [.command, .shift])
            } else {
                Button("Close Window") { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut("w")
            }
        }
        CommandGroup(replacing: .importExport) {
            // Haptic Composer's editor uses Shift-Command-I.
            Button("Import…") { session?.perform(.importFiles) }.keyboardShortcut("i", modifiers: [.command, .control]).disabled(covered)
            Button("Export…") { session?.perform(.export) }.keyboardShortcut("e", modifiers: [.command, .shift]).disabled(covered)
            let front = session.flatMap { $0.model.asset($0.frontID) }
            Button("Send to Game") { if let front { session?.perform(.sendToGame(front.id)) } }
                .disabled(covered || front.map { session?.model.forGames.contains($0.kind) != true || $0.state == .missing } ?? true)
            Button("Rebuild All…") { session?.perform(.rebuildAll) }.keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(covered || session?.model.assets.contains { $0.state == .outOfDate } != true)
            if let session, session.frontPlace == .project, let front = session.model.asset(session.model.active ?? session.model.marked) { CompareMenu(model: session.model, asset: front).disabled(covered) } else { Button("Compare With…") {}.disabled(true) }
            Button("Make Variations…") { if let front { session?.perform(.makeVariations(front.id)) } }
            Button("Versions…") { if let front { session?.perform(.showVersions(front.id)) } }.disabled(covered || front.map { $0.link != nil || $0.state == .missing } ?? true)
                .disabled(covered || front.map { session?.model.canVary($0) != true } ?? true)
            Divider()
            // No shortcut for Remove: Command-Delete also deletes in text fields and in the studios.
            Button("Rename…") { if let front { session?.perform(.rename(front.id)) } }.disabled(covered || front == nil)
            Button("Show in Finder") { if let front { session?.perform(.showInFinder(front.id)) } }.disabled(front == nil || front?.state == .missing)
            Divider()
            Button("Empty Removed Items…") { Task { await session?.askToEmptyRemoved() } }.disabled(covered || session?.hasRemoved != true)
        }
        CommandGroup(replacing: .undoRedo) { UndoItems(session: session) }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Find an Asset") { session?.model.find() }.keyboardShortcut("f").disabled(covered)
        }
        // There is no help book. The menu keeps the system's search through all menus.
        CommandGroup(replacing: .help) {}
        CommandGroup(after: .sidebar) {
            if let session, !session.frontPanes.isEmpty {
                // Only the editor in front gets Command-1 and so on.
                ForEach(Array(session.frontPanes.prefix(9).enumerated()), id: \.offset) { index, name in
                    Button(name) { session.showPane(index) }.keyboardShortcut(KeyEquivalent(Character("\(index + 1)"))).disabled(covered)
                }
                Divider()
            }
            if let model = session?.model {
                @Bindable var model = model
                // Not "Tab" and not Control-Tab: those are the system's window tabs.
                let fixed = covered || model.tabs.count < 2 || session?.frontPlace != .project
                Button("Show Previous Asset") { model.showTab(-1) }.keyboardShortcut("[", modifiers: [.command, .shift]).disabled(fixed)
                Button("Show Next Asset") { model.showTab(1) }.keyboardShortcut("]", modifiers: [.command, .shift]).disabled(fixed)
                Divider()
                // Four studios use the same shortcut for their own inspector.
                let own = session.flatMap { $0.frontPlace == .project ? nil : $0.model.asset($0.frontID) }
                Toggle("Show Inspector", isOn: own.map { model.inspector(of: $0.id) } ?? $model.inspectorIsOpen).keyboardShortcut("i", modifiers: [.command, .option])
                    .disabled(own.map { model.ownInspector.contains($0.kind) } ?? model.editorHasInspector)
                Toggle("Show Details", isOn: $model.showDetails).keyboardShortcut("i").disabled(own != nil || !model.editorHasInspector)
                Button("Quick Look") { model.toggleQuickLook() }.keyboardShortcut("y").disabled(covered || session?.frontPlace != .project || !model.canQuickLook)
                Picker("Activity", selection: $model.drawer) {
                    Text("Hidden").tag(ShellModel.Drawer?.none)
                    Text("Jobs").tag(ShellModel.Drawer?.some(.jobs))
                    Text("Log").tag(ShellModel.Drawer?.some(.log))
                    Text("Agent activity").tag(ShellModel.Drawer?.some(.agent))
                }
                Divider()
            }
        }
        CommandMenu("Commands") {
            Button("Search Commands…") { session?.model.showCommands.toggle() }.keyboardShortcut("k").disabled(covered)
            Divider()
            ForEach(state.environment.registry.modules.map { $0.descriptor }, id: \.id) { tool in
                Menu(tr(tool.name)) {
                    ForEach(state.environment.registry.menu(of: tool.id), id: \.name) { command in
                        Button(tr(command.summary)) { session?.perform(.run(command.name)) }
                    }
                }
                .disabled(covered)
            }
        }
    }
}

/// The one list behind Command-K and the Commands menu.
extension CommandRegistry {
    /// All but project.init: File > New Project… does that, because a window opens for the new project.
    var forTheWindow: [Command] { commands.filter { $0.name != "project.init" } }

    /// Commands about assets and jobs belong to the project, not to one tool.
    func menu(of tool: String) -> [Command] {
        let starts = tool == "project" ? ["project.", "asset.", "job."] : [tool + "."]
        return forTheWindow.filter { command in starts.contains { command.name.hasPrefix($0) } }
    }
}

/// One Undo and one Redo. While someone types, they act on the text.
private struct UndoItems: View {
    let session: ProjectSession?
    var body: some View {
        Button(session?.frontUndo.map { String(localized: "Undo \($0)") } ?? String(localized: "Undo")) {
            let field = Self.field
            if let manager = field?.undoManager, manager.canUndo { manager.undo() } else { session?.undo(typing: field != nil) }
        }
        .keyboardShortcut("z")
        Button(session?.frontRedo.map { String(localized: "Redo \($0)") } ?? String(localized: "Redo")) {
            let field = Self.field
            if let manager = field?.undoManager, manager.canRedo { manager.redo() } else { session?.redo(typing: field != nil) }
        }
        .keyboardShortcut("z", modifiers: [.command, .shift])
    }
    /// The text that has the cursor. Text that can only be selected doesn't count.
    private static var field: NSTextView? { (NSApp.keyWindow?.firstResponder as? NSTextView).flatMap { $0.isEditable ? $0 : nil } }
}
