import AppKit
import UniformTypeIdentifiers

/// What a save panel of the tool is for. Each editor lists its own in GameExports.swift, and a test compares that list with the tool's source.
enum SavePanelUse {
    /// A file for a game. The app's export command writes it, into the project's Exports folder with an origin file and a line in the log.
    case game
    /// A file for a game that no command can write yet. The person picks the place.
    case noCommand
    /// A report, a picture, or the tool's own settings. The person picks the place.
    case personal
    /// Nothing in this app reaches it.
    case unused
}

/// Stands in for AppKit's panel in the tool's code. It is the real panel, except where the tool would write a file for a game:
/// there it hands the choice to the app and answers as if the person had cancelled, so the tool writes nothing.
@MainActor final class NSSavePanel {
    /// The tool's file and function, such as "Editor.swift save".
    let place: String
    /// What the tool knows about the choice, where the panel's own settings don't tell. The build adds it. See the target's build rules.
    var choice: Any?
    /// The app shows its own form now.
    private(set) var isHandedOver = false

    init(_ choice: Any? = nil, file: String = #fileID, function: String = #function) {
        self.choice = choice
        place = Self.place(file, function)
    }
    static func place(_ file: String, _ function: String) -> String {
        (file.split(separator: "/").last.map(String.init) ?? file) + " " + function.prefix { $0 != "(" }
    }

    var nameFieldStringValue = "" { didSet { real?.nameFieldStringValue = nameFieldStringValue } }
    var title: String! { didSet { real?.title = title } }
    var message: String! { didSet { real?.message = message } }
    var canCreateDirectories = true { didSet { real?.canCreateDirectories = canCreateDirectories } }
    var allowedContentTypes: [UTType] = [] { didSet { real?.allowedContentTypes = allowedContentTypes } }
    var directoryURL: URL? { didSet { real?.directoryURL = directoryURL } }
    var accessoryView: NSView? { didSet { real?.accessoryView = accessoryView } }
    weak var delegate: (any NSOpenSavePanelDelegate)? { didSet { real?.delegate = delegate } }
    private(set) var url: URL?

    private var real: AppKit.NSSavePanel?
    /// Tests answer here, so no panel comes up.
    static var answer: ((NSSavePanel) -> URL?)?

    func runModal() -> NSApplication.ModalResponse {
        // A panel that isn't in the list is the real one, never a button that does nothing.
        if savePanels[place] == .game, let fields = gameExport(self), exportForGame(fields) {
            isHandedOver = true
            return .cancel
        }
        if let answer = Self.answer {
            url = answer(self)
            return url == nil ? .cancel : .OK
        }
        let panel = AppKit.NSSavePanel()
        panel.nameFieldStringValue = nameFieldStringValue
        if let title { panel.title = title }
        if let message { panel.message = message }
        panel.canCreateDirectories = canCreateDirectories
        panel.allowedContentTypes = allowedContentTypes
        if let directoryURL { panel.directoryURL = directoryURL }
        panel.accessoryView = accessoryView
        panel.delegate = delegate
        real = panel
        defer { real = nil }
        let response = panel.runModal()
        url = panel.url
        return response
    }
}

/// Asks the app to export from the editor in front. False when no app listens, so the caller goes on as the tool would.
@MainActor func exportForGame(_ fields: [String: String]) -> Bool {
    guard let front = EditorRequests.front, let ask = front.onExport else { return false }
    ask(front.product?().map { fields.merging(["product": $0.path]) { $1 } } ?? fields)
    return true
}
