import Darwin
import Foundation

/// What is kept in .gametools/removed, and what deleting it costs.
public struct RemovedItems: Sendable, Hashable {
    /// Files and folders, as someone looking into the folder would count them.
    public let count: Int
    public let bytes: Int64
    /// The steps that can't be undone or redone afterwards, oldest first. They leave the history.
    public let steps: [ProjectStep]
}

/// Earlier versions, removed assets, and work that was in the way of something newer all stay in .gametools/removed until a person
/// deletes them. This is not part of `ProjectAccess`, and there is no command for it: tools, the command line and agents don't get it.
extension ProjectStore {
    private var removedPath: String { rootPath + "/.gametools/removed" }

    public func hasRemovedItems() -> Bool {
        (try? checkLinks(".gametools/removed")) != nil && (try? Disk.names(in: removedPath))?.contains { $0 != ".DS_Store" } == true
    }

    public func removedItems() throws -> RemovedItems {
        try requireOpen()
        try checkLinks(".gametools/removed")
        lookAtKept()
        let count = try Disk.names(in: removedPath).count { $0 != ".DS_Store" }
        let leaving = Set(log.withoutRemoved().leaving.map(\.id))
        return RemovedItems(count: count, bytes: Disk.stamp(removedPath)?.bytes ?? 0, steps: history().filter { leaving.contains($0.id) })
    }

    /// Deletes them for good. `shown` is what the person was told and agreed to. When it is something else by now, nothing happens
    /// and the error is "approval.changed".
    ///
    /// The shorter history is on disk before the first file goes. So a crash can leave files that no step needs, which the next
    /// emptying takes, but never a step whose content is gone.
    public func emptyRemoved(_ shown: RemovedItems) throws {
        try ready()   // finishes a journal, or fails. It holds a history of its own, and its files may be on the way.
        guard try Disk.item(rootPath + "/.gametools/journal.json") == nil else { throw Journal.unreadable }
        guard try removedItems() == shown else {
            throw CommandError("approval.changed", "The removed items have changed since you were asked.", next: "Look at them again.")
        }
        checkpoint("emptying")
        let next = log.withoutRemoved()
        if !next.leaving.isEmpty {
            try Disk.replaceFile(rootPath + "/.gametools/log.json", with: Self.encoder.encode(next.log), temporary: rootPath + "/.gametools/log.json.new", full: true)
            log = next.log
        }
        checkpoint("history")
        var count = 0
        try Disk.empty(removedPath) { count += 1; checkpoint("deleted \(count)") }
        checkpoint("emptied")
    }
}

extension Step {
    /// Undoing it takes content from .gametools/removed.
    var undoNeedsKept: Bool { kind == .replace || keptHash != nil }
    /// Redoing it takes content from .gametools/removed.
    var redoNeedsKept: Bool { (kind == .add || kind == .replace) && after?.linked != true }
}

extension StepLog {
    /// What still works when .gametools/removed is empty, and the steps that don't. Undo goes back one step at a time, so a step
    /// that can't be undone takes the ones before it along, and one that can't be redone takes the ones after it.
    func withoutRemoved() -> (log: StepLog, leaving: [Step]) {
        let first = steps[..<position].lastIndex(where: \.undoNeedsKept).map { $0 + 1 } ?? 0
        let end = steps[position...].firstIndex(where: \.redoNeedsKept) ?? steps.count
        var next = self
        next.steps = Array(steps[first..<end])
        next.position = position - first
        return (next, Array(steps[..<first] + steps[end...]))
    }
}

extension Disk {
    /// Deletes everything in a folder and keeps the folder. It works from open folder to open folder and not with paths, so a link is
    /// itself deleted and never followed, also one that is put in the way at this moment. What can't be deleted doesn't keep the rest:
    /// the first error comes at the end. `deleted` is called for each thing that is gone.
    static func empty(_ folder: String, deleted: () -> Void = {}) throws {
        let fd = try open(folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY)
        defer { close(fd) }
        try empty(fd, folder, deleted)
    }

    private static func empty(_ fd: Int32, _ path: String, _ deleted: () -> Void) throws {
        guard let stream = fdopendir(fcntl(fd, F_DUPFD_CLOEXEC, 0)) else { throw failure("open", path) }
        var names: [String] = [], first: (any Error)?
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) } }
            if name != ".", name != ".." { names.append(name) }
        }
        closedir(stream)
        var own = stat()
        guard fstat(fd, &own) == 0 else { throw failure("read", path) }
        for name in names {
            do { try delete(name, in: fd, path + "/" + name, own.st_dev); deleted() } catch { first = first ?? error }
        }
        if let first { throw first }
    }

    private static func delete(_ name: String, in parent: Int32, _ path: String, _ device: dev_t) throws {
        var s = stat()
        guard fstatat(parent, name, &s, AT_SYMLINK_NOFOLLOW) == 0 else { if errno == ENOENT { return }; throw failure("delete", path) }
        guard s.st_mode & S_IFMT == S_IFDIR else {
            guard unlinkat(parent, name, 0) == 0 || errno == ENOENT else { throw failure("delete", path) }
            return
        }
        guard s.st_dev == device else { throw failure("delete", path, EBUSY) }   // another disk is mounted there
        // A folder that came in without write permission can't be emptied before it has it.
        if s.st_mode & S_IRWXU != S_IRWXU { fchmodat(parent, name, s.st_mode & 0o7777 | S_IRWXU, AT_SYMLINK_NOFOLLOW) }
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw failure("delete", path) }
        defer { close(fd) }
        try empty(fd, path, {})
        guard unlinkat(parent, name, AT_REMOVEDIR) == 0 || errno == ENOENT else { throw failure("delete", path) }
    }
}
