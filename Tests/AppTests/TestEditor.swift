import Foundation
import SwiftUI
import Synchronization
@testable import GTApp

/// Stands in for a studio's editor of a light project. A test changes its content, and can hold up its writing.
@MainActor final class TestEditor: FileEditor {
    /// Closed, it holds up the writing of snapshots.
    final class Door: Sendable {
        private let state = Mutex((isClosed: false, waiting: 0))
        var isClosed: Bool { get { state.withLock { $0.isClosed } } set { state.withLock { $0.isClosed = newValue } } }
        var waiting: Int { state.withLock { $0.waiting } }
        func pass() {
            state.withLock { $0.waiting += 1 }
            while isClosed { usleep(5000) }
            state.withLock { $0.waiting -= 1 }
        }
    }
    struct Snapshot: FileSnapshot {
        let data: Data, door: Door
        func write(to url: URL) throws { door.pass(); try data.write(to: url, options: .withoutOverwriting) }
    }
    let view = AnyView(EmptyView())
    var isActive = false
    let undoManager = UndoManager()
    var onChange: (() -> Void)?
    /// Set by a test, as an edit.
    var data: Data { didSet { onChange?() } }
    private(set) var saved: Data
    var isDirty: Bool { data != saved }
    let product: EditorProduct? = EditorProduct(kind: "lightbake", command: "light.bake", field: "light")
    var onMake: (() -> Void)?
    let door = Door()
    private(set) var reloads = 0

    init(_ url: URL) throws { data = try Data(contentsOf: url); saved = data }
    func snapshot() throws -> any FileSnapshot { Snapshot(data: data, door: door) }
    func markSaved(_ snapshot: any FileSnapshot, at url: URL) throws { if let snapshot = snapshot as? Snapshot { saved = snapshot.data } }
    func reload(from url: URL) throws { saved = try Data(contentsOf: url); data = saved; reloads += 1 }
    func close() {}
}
