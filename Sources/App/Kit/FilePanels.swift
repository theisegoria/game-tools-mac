import AppKit
import UniformTypeIdentifiers

@MainActor enum FilePanels {
    nonisolated static func isPicture(_ url: URL) -> Bool { UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false }

    /// Files or folders. A tool's asset can be a folder.
    static func filesToImport() async -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose pictures, or files that one of the tools made.")
        panel.prompt = String(localized: "Import")
        return await show(panel) ? panel.urls : []
    }

    static func inputPath(_ message: String) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.message = message
        return await show(panel) ? panel.url : nil
    }

    static func projectToOpen() async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = String(localized: "Choose a project folder.")
        panel.prompt = String(localized: "Open")
        return await show(panel) ? panel.url : nil
    }

    static func newProject() async -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldLabel = String(localized: "Project:")
        panel.nameFieldStringValue = String(localized: "My Game")
        panel.message = String(localized: "A project is an ordinary folder.")
        panel.prompt = String(localized: "Create")
        return await show(panel) ? panel.url : nil
    }

    /// For edits that can't be saved in the project. The name keeps the file's extension.
    static func placeForCopy(_ fileName: String) async -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileName
        if let type = UTType(filenameExtension: (fileName as NSString).pathExtension) { panel.allowedContentTypes = [type] }
        panel.message = String(localized: "The copy is an ordinary file. You can import it into a project later.")
        return await show(panel) ? panel.url : nil
    }

    static func showInFinder(_ files: [URL]) { NSWorkspace.shared.activateFileViewerSelecting(files) }

    private static func show(_ panel: NSSavePanel) async -> Bool { await panel.begin() == .OK }
}
