import Foundation
import GTCore
import Observation

/// Rebuilds the assets that are out of date, each in its place, sources before what was made from them.
/// Every one goes through `asset.rebuild`, so a training waits for the person's approval in Jobs, as always. This never approves anything.
@MainActor @Observable public final class RebuildAll {
    public enum State: Hashable, Sendable {
        /// Not begun, perhaps because a source comes first.
        case waiting
        case running
        /// Its job is in Jobs and starts after the person's yes.
        case needsApproval
        /// The new version is in the project.
        case done
        /// Nothing was changed. The reason is in the person's language.
        case skipped(String)
        case failed(String)
        public var isFinished: Bool { switch self { case .done, .skipped, .failed: true; case .waiting, .running, .needsApproval: false } }
    }

    public struct Item: Identifiable, Hashable, Sendable {
        /// What `project.outdated` says. Its `problem` is in the person's language.
        public let asset: OutdatedAsset
        public var id: String { asset.id }
        public var canRebuild: Bool { asset.problem == nil }
        /// Part of the run that `start` began.
        public fileprivate(set) var isChosen = false
        public fileprivate(set) var state = State.waiting
        public fileprivate(set) var job: Int?
        /// 0 to 1.
        public fileprivate(set) var progress = 0.0
        /// What needs this one can't go on.
        fileprivate var stopsOthers = false
    }

    /// Sources first.
    public private(set) var items: [Item] = []
    public private(set) var isLoading = false
    public private(set) var isRunning = false
    /// `cancel` was called, and jobs may still be stopping.
    public private(set) var isCanceling = false
    /// Why the list could not be read.
    public private(set) var problem: String?

    @ObservationIgnored private weak var session: ProjectSession?
    @ObservationIgnored private var asked: Set<Int> = []
    @ObservationIgnored private var work: Task<Void, Never>?

    public init(_ session: ProjectSession) { self.session = session }

    /// Reads the list again. Not during a run. Unsaved edits are saved only by `start`, so what they make out of date is not in it yet.
    public func load() async {
        guard !isRunning, !isLoading, let session else { return }
        isLoading = true
        defer { isLoading = false }
        let answer = await session.run("project.outdated")
        guard !isRunning else { return }
        do {
            if let error = answer.error { throw error }
            let rows = try JSONDecoder().decode([OutdatedAsset].self, from: (answer.result["assets"] ?? []).data())
            items = rows.map { Item(asset: $0.inWords) }
            problem = nil
        } catch {
            items = []
            problem = ProjectSession.words(error)
        }
    }

    /// Rebuilds the ones with these ids, or all that can be. Comes back at once.
    public func start(_ chosen: Set<String>? = nil) {
        guard !isRunning, session != nil else { return }
        for i in items.indices {
            items[i] = Item(asset: items[i].asset)
            items[i].isChosen = items[i].canRebuild && chosen?.contains(items[i].id) ?? true
        }
        guard items.contains(where: \.isChosen) else { return }
        asked = []
        isCanceling = false
        isRunning = true
        work = Task {
            await run()
            isRunning = false
            isCanceling = false
        }
    }

    /// Starts nothing more, and stops the jobs of this run. What is done stays.
    public func cancel() { if isRunning { isCanceling = true } }

    /// Waits for the end of the run.
    public func finish() async { await work?.value }

    // MARK: The run

    private func run() async {
        while true {
            // Not kept between two rounds, so a closed project can go.
            guard let session, await session.store.isOpen else { return closed() }
            for id in items.filter({ $0.isChosen && $0.state == .waiting }).map(\.id) {
                guard isCanceling || !stop(id) else { continue }
                if isCanceling { end(id, .skipped(String(localized: "Canceled."))) } else if isReady(id) { await begin(id, session) }
            }
            if isCanceling { await stopJobs(session) }
            await follow(session)
            if !items.contains(where: { $0.isChosen && !$0.state.isFinished }) { return }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private func closed() {
        for item in items where item.isChosen && !item.state.isFinished { end(item.id, .skipped(String(localized: "The project was closed."))) }
    }

    private func change(_ id: String, _ body: (inout Item) -> Void) {
        if let i = items.firstIndex(where: { $0.id == id }) { body(&items[i]) }
    }
    private func end(_ id: String, _ state: State, stopsOthers: Bool? = nil) {
        change(id) { $0.state = state; $0.stopsOthers = stopsOthers ?? (state != .done) }
    }

    /// The sources of this one that are rebuilt in the same run.
    private func sources(of id: String) -> [Item] {
        guard let item = items.first(where: { $0.id == id }) else { return [] }
        return items.filter { $0.isChosen && item.asset.after.contains($0.id) }
    }
    private func isReady(_ id: String) -> Bool { sources(of: id).allSatisfy(\.state.isFinished) }
    /// Skips it when a source of it was not rebuilt. True then.
    private func stop(_ id: String) -> Bool {
        guard let source = sources(of: id).first(where: { $0.state.isFinished && $0.stopsOthers }) else { return false }
        end(id, .skipped(String(localized: "\(source.asset.name) was not rebuilt.")))
        return true
    }

    private func begin(_ id: String, _ session: ProjectSession) async {
        change(id) { $0.state = .running }
        do {
            guard try await session.saveBeforeRebuild(id) else {
                return end(id, .failed(String(localized: "Its unsaved edits could not be saved.")))
            }
            // The new version of its source may differ only in things that don't count.
            if try await session.store.state(of: session.store.asset(id)) == .current {
                return end(id, .skipped(String(localized: "It is up to date.")), stopsOthers: false)
            }
            guard !isCanceling else { return change(id) { $0.state = .waiting } }
            let answer = await session.run("asset.rebuild", input: ["asset": .string(id)])
            if let error = answer.error { throw error }
            guard let job = answer.job else { return end(id, .done) }
            change(id) { $0.job = job }
        } catch let error as CommandError where error.code == "project.closed" {
            closed()
        } catch { end(id, .failed(ProjectSession.words(error))) }
    }

    private func stopJobs(_ session: ProjectSession) async {
        for item in items where !item.state.isFinished {
            if let job = item.job, asked.insert(job).inserted { await session.run("job.cancel", input: ["job": .int(job)]) }
        }
    }

    /// Takes over how the jobs are doing.
    private func follow(_ session: ProjectSession) async {
        for item in items where !item.state.isFinished {
            guard let number = item.job else { continue }
            let job: JobStatus
            do { job = try await session.center.job(number) } catch { end(item.id, .failed(ProjectSession.words(error))); continue }
            if item.progress != job.progress { change(item.id) { $0.progress = job.progress } }
            switch job.state {
            case .waitingForApproval: show(item, .needsApproval)
            case .queued, .running, .paused, .stopping: show(item, .running)
            case .canceled:
                end(item.id, .skipped(item.state == .needsApproval && !isCanceling ? String(localized: "It was declined.") : String(localized: "Canceled.")))
            case .failed: end(item.id, .failed(job.error.map(ProjectSession.words) ?? tr(job.message)))
            case .done:
                guard let made = job.asset else {
                    // The session takes it into the project. What needs it waits until then.
                    if let error = job.error { end(item.id, .failed(ProjectSession.words(error))) } else { show(item, .running); session.needsRefresh(.jobs) }
                    continue
                }
                if made == item.id { end(item.id, .done); continue }
                let name = (try? await session.store.asset(made))?.name ?? job.request.resultName
                end(item.id, .failed(String(localized: "It was changed or removed meanwhile, so the result was added as \(name).")))
            }
        }
    }
    private func show(_ item: Item, _ state: State) { if item.state != state { change(item.id) { $0.state = state } } }
}

extension OutdatedAsset {
    /// The same with its problem in the person's language.
    fileprivate var inWords: OutdatedAsset {
        var row = self
        row.problem = problem?.inWords
        return row
    }
}

extension ProjectSession {
    /// Saves the edits that a rebuild would miss: those in its sources, and the asset's own, so that undo brings them back.
    /// Throws the reason when it can't be rebuilt. False when saving failed, and then a question says why.
    func saveBeforeRebuild(_ id: String) async throws -> Bool {
        let plan = try await RebuildPlan(store.asset(id), registry: environment.registry, project: store)
        var input: [String: JSONValue] = [:]
        if case .object(let given) = plan.input { input = given }
        input["assets"] = .array([.string(id)] + (plan.asset.origin?.sources.map { .string($0.asset) } ?? []))
        return await saveEdits(for: plan.command, .object(input))
    }
}
