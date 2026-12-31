import Foundation
import StudioKit

// This folder is compiled into the seven editors whose tools share one kind of document.

/// A studio's document at one moment. Taking it is cheap, and `encoded()` may run anywhere.
public struct EditorSnapshot: Sendable {
    let project: Project
    let history: HistoryTimeline

    init(_ document: StudioDocument) throws {
        project = document.project
        history = try document.history ?? HistoryTimeline(data: document.project.encoded(), tool: Studio.cli)
    }

    /// The exact bytes the tool would save, with its history when that is on.
    func encoded() throws -> Data { try StudioDocumentSnapshot(project: project, history: history).encoded() }

    /// The fields of the file that this version of the tool doesn't know, right after the file was read. Saving drops them.
    /// `find` compares the project as it is stored with the same project read and encoded again. It gets a function that reads a project.
    public func unknownFields(_ find: (_ file: Data, _ saved: Data, _ reads: (Data) throws -> Void) throws -> [String]) throws -> [String] {
        try find(history.current, project.encoded()) { _ = try Project.read($0) }
    }
}

extension EditorRequests {
    /// The tool drops the oldest steps of a full history without a word. Tells the app the first time.
    func compare(_ before: HistoryTimeline?, _ after: HistoryTimeline?) {
        guard let before, let after, after.enrolled else { return }
        // An edit after undoing everything replaces the first step too. That is no loss of old ones.
        let lostOld = before.cursor > 0 && after.steps.first != before.steps.first
        // When not even one step fits, an edit leaves none.
        let lostNew = after.steps.isEmpty && after.current != before.current
        guard lostOld || lostNew else { return }
        onHistoryCut?()
        onHistoryCut = nil
    }
}
