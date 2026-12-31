import Foundation
import StudioKit
import Synchronization

/// The finished bakes that open editors may show. The tool asks for a result by project only, so the shelf is shared.
/// Sharing is safe: a bake answers only for a project with the same scene and training settings.
final class BakeShelf: Sendable {
    static let shared = BakeShelf()

    private struct State {
        var bakes: [UUID: [LightBake]] = [:]
        var canAsk: Set<UUID> = []
        /// Reading a bake takes a moment, and the editor asks again after every change of a gain.
        var last: (url: URL, field: BakedField)?
    }
    private let state = Mutex(State())

    func set(_ bakes: [LightBake], for editor: UUID) { state.withLock { $0.bakes[editor] = bakes; $0.last = nil } }
    func setCanAsk(_ canAsk: Bool, for editor: UUID) {
        state.withLock { if canAsk { $0.canAsk.insert(editor) } else { $0.canAsk.remove(editor) } }
    }
    func remove(_ editor: UUID) { state.withLock { $0.bakes[editor] = nil; $0.canAsk.remove(editor); $0.last = nil } }
    var isEmpty: Bool { state.withLock { $0.bakes.values.allSatisfy(\.isEmpty) } }
    var canAsk: Bool { state.withLock { !$0.canAsk.isEmpty } }

    /// A bake that fits, if possible one that also holds the extras asked for.
    func bake(for project: Project, cpuReference: Bool = false, gpuTiming: Bool = false) -> LightBake? {
        let fitting = state.withLock { $0.bakes.values.flatMap { $0 } }.filter { $0.fits(project) }
        func score(_ m: LightBake.Manifest) -> Int { (cpuReference && m.cpuReference ? 2 : 0) + (gpuTiming && m.gpuTiming ? 1 : 0) }
        return fitting.max { score($0.manifest) < score($1.manifest) }
    }

    func field(_ bake: LightBake) throws -> BakedField {
        if let last = state.withLock({ $0.last }), last.url == bake.url { return last.field }
        let field = try BakedField(bake)
        state.withLock { $0.last = (bake.url, field) }
        return field
    }
}
