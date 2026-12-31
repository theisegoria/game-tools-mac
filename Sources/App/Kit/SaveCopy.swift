import Foundation
import GTCore

/// Edits that the project can't take, because the file or its asset is gone or was changed.
extension ProjectSession {
    func tellRefused(_ id: String, _ message: String) {
        ask(Question(title: String(localized: "\(name(of: id)) was not saved"), message: message, about: id, choices: [
            .init("copy", String(localized: "Save a Copy…")) { [weak self] in Task { await self?.saveCopy(id) } },
            Question.ok(),
        ]))
    }

    /// Writes the edits to a file that the person chooses. The project and the editor stay as they are.
    @discardableResult
    func saveCopy(_ id: String) async -> Bool {
        guard let open = editors[id] else { return false }
        guard let place = await environment.placeForCopy((open.asset.path as NSString).lastPathComponent) else { return false }
        do {
            let snapshot = try open.editor.snapshot(), changes = open.changes
            try await Task.detached { try Self.write(snapshot, over: place) }.value
            addEvent(String(localized: "Saved a copy of \(open.asset.name)"), command: "", caller: .hand)
            // With its asset gone, the copy is all there is to keep.
            if records[id] == nil, open.changes == changes, editors[id] === open { discard(id); model.close(id) }
            return true
        } catch {
            tell(error, about: id)
            return false
        }
    }

    /// A snapshot is written only where nothing is yet, and some are folders. So it is made beside `place` and then takes its place.
    nonisolated private static func write(_ snapshot: any FileSnapshot, over place: URL) throws {
        let files = FileManager.default
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: place, create: true)
        defer { try? files.removeItem(at: folder) }
        let new = folder.appending(path: place.lastPathComponent)
        try snapshot.write(to: new)
        if files.fileExists(atPath: place.path(percentEncoded: false)) { _ = try files.replaceItemAt(place, withItemAt: new) } else { try files.moveItem(at: new, to: place) }
    }
}
