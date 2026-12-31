import CoreServices
import Foundation

/// Reports changes to a project's files. The system groups fast changes, so a hundred writes make only a few calls.
/// It also sees writes deep inside asset folders and job folders, which a watch on one folder does not.
@MainActor final class ProjectWatcher {
    struct Scope: OptionSet, Sendable {
        let rawValue: Int
        static let assets = Scope(rawValue: 1), jobs = Scope(rawValue: 2), all: Scope = [.assets, .jobs]
    }

    private final class Box: Sendable {
        let root: String
        let report: @Sendable (Scope) -> Void
        init(_ root: String, _ report: @escaping @Sendable (Scope) -> Void) { self.root = root; self.report = report }
    }
    private var stream: FSEventStreamRef?
    private var box: Unmanaged<Box>?

    /// nil when the system refuses. The session then relies on its slow check.
    init?(root: URL, onChange: @escaping @Sendable (Scope) -> Void) {
        let path = root.path(percentEncoded: false)
        let clean = path.hasSuffix("/") ? String(path.dropLast()) : path
        let box = Unmanaged.passRetained(Box(clean, onChange))
        var context = FSEventStreamContext(version: 0, info: box.toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes
        guard let stream = FSEventStreamCreate(nil, Self.callback, &context, [clean] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2, UInt32(flags)) else {
            box.release()
            return nil
        }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "gametools.watch", qos: .utility))
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream); FSEventStreamRelease(stream); box.release()
            return nil
        }
        self.stream = stream; self.box = box
    }

    /// Runs on the watch queue, so it must not belong to the main actor.
    private nonisolated static let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
        guard let info else { return }
        let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
        let names = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
        var scope: Scope = names.count == count ? [] : .all
        for (i, name) in names.enumerated() {
            if flags[i] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 { scope = .all }
            scope.formUnion(ProjectWatcher.scope(of: name, in: box.root))
        }
        if !scope.isEmpty { box.report(scope) }
    }

    nonisolated static func scope(of path: String, in root: String) -> Scope {
        guard path.hasPrefix(root + "/") else { return [] }
        let relative = path.dropFirst(root.count + 1)
        if relative == "Assets" || relative.hasPrefix("Assets/") || relative == "project.json" { return .assets }
        return relative.hasPrefix(".gametools/jobs") ? .jobs : []
    }

    /// Call before letting go of the watcher.
    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
        // A last call may still be on the queue, so the box outlives it.
        if let box {
            self.box = nil
            Task { try? await Task.sleep(for: .seconds(5)); box.release() }
        }
    }
}
