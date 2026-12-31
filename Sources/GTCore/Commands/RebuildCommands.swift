import Foundation
import Synchronization

/// How an asset is made again: the command of its origin, with the settings and sources it had.
/// The origin comes from project.json, which anyone may have written, so only commands that make an asset count.
public struct RebuildPlan: Sendable {
    public let asset: Asset
    public let command: Command
    public let input: JSONValue

    /// Throws the reason when it can't be rebuilt. `busy` are the jobs that already rebuild an asset, by its id.
    public init(_ asset: Asset, registry: CommandRegistry, project: any ProjectAccess, busy: [String: Int] = [:]) async throws {
        let name = asset.name
        if let job = busy[asset.id] {
            throw CommandError("rebuild.running", "Job \(job) is already rebuilding \(name).", next: "Wait for it, or cancel it first.")
        }
        guard !asset.isLinked else { throw ProjectStore.linked(asset) }
        guard let origin = asset.origin else {
            throw CommandError("rebuild.noOrigin", "The project doesn't say how \(name) was made.", next: "Make a new one from its source.")
        }
        guard let command = registry.command(origin.command) else {
            throw CommandError("rebuild.unknownCommand", "\(name) was made with \(origin.command), which is not available here.")
        }
        var isJob = false
        if case .job = command.effect { isJob = true }
        // project., asset. and job. commands bring files in, or act on what is already there.
        guard isJob || command.effect == .write, !command.personOnly, !ProjectModule.ownPrefixes.contains(where: command.name.hasPrefix) else {
            throw CommandError("rebuild.imported", "\(name) was not made in this project, so there is nothing to run again.", next: "Import the newer file.")
        }
        let fields = command.input.fields
        var input: [String: JSONValue] = [:]
        if case .object(let settings) = origin.settings {
            let known = Set(fields.map(\.name))
            input = settings.filter { known.contains($0.key) && $0.value != .null }
        }
        // An origin holds only the name of a file outside the project.
        guard !fields.contains(where: { $0.kind == .inputPath && input[$0.name] != nil }) else {
            throw CommandError("rebuild.fromFile", "\(name) was made from a file outside the project.", next: "Make a new one from that file.")
        }
        // A new run starts from the beginning, not from an earlier one's checkpoint.
        input["resume"] = nil
        // Some jobs name what they work on only as a source.
        if isJob { for source in origin.sources where input[source.role] == nil && fields.contains(where: { $0.name == source.role }) { input[source.role] = .string(source.asset) } }
        if fields.contains(where: { $0.name == "name" }) { input["name"] = .string(name) }
        guard fields.allSatisfy({ !$0.required || input[$0.name] != nil }) else {
            throw CommandError("rebuild.missingInput", "\(name) was changed after it was made.", next: "Make a new one from its source.")
        }

        switch try await project.state(of: asset) {
        case .changedOutside: throw ProjectStore.changedOutside(asset)
        case .missing: throw ProjectStore.missing(asset)
        case .current, .outOfDate: break
        }
        let all = await project.assets()
        for source in origin.sources {
            guard let from = all.first(where: { $0.id == source.asset }) else {
                throw CommandError("rebuild.sourceMissing", "Something that \(name) was made from is no longer in the project: \(source.role).", next: "Make a new one from another source.")
            }
            switch try await project.state(of: from) {
            case .changedOutside: throw ProjectStore.changedOutside(from)
            case .missing: throw ProjectStore.missing(from)
            case .current, .outOfDate: break
            }
        }
        self.asset = asset; self.command = command; self.input = .object(input)
    }

    /// The registry checks the input and the caller's rights, as for every command. Only where the result goes is different.
    func run(_ registry: CommandRegistry, _ context: CommandContext, dryRun: Bool) async throws -> CommandAnswer {
        let project = RebuildProject(base: try context.requireProject(), target: asset)
        let answer = await registry.run(command.name, input: input, context: CommandContext(
            caller: context.caller, project: project, jobs: context.jobs.map { RebuildJobs(base: $0, target: asset) }, dryRun: dryRun, allowRead: context.allowRead))
        if let error = answer.error { throw error }
        guard dryRun || answer.job != nil || project.isReplaced else { throw project.refused }
        return answer
    }

    static func busy(_ jobs: (any JobAccess)?) async throws -> [String: Int] {
        guard let jobs = jobs as? any ReplacingJobs else { return [:] }
        var found: [String: Int] = [:]
        for job in try await jobs.jobs() where !job.state.isFinished { if let asset = await jobs.replacement(of: job.id)?.asset { found[asset] = job.id } }
        return found
    }
}

/// One line of `project.outdated`.
public struct OutdatedAsset: Sendable, Hashable, Codable, Identifiable {
    public let id: String
    public let name: String
    public let kind: String
    /// The command that makes it again. nil when the project doesn't say.
    public let command: String?
    public internal(set) var job = false
    public internal(set) var gpu = false
    /// Seconds.
    public internal(set) var timeLimit: Double?
    /// Bytes.
    public internal(set) var diskEstimate: Int?
    /// It is up to date now, and will not be once the assets in `after` are rebuilt.
    public let follows: Bool
    /// Its sources that are in this list and can be rebuilt. They come first.
    public let after: [String]
    /// Why it can't be rebuilt.
    public var problem: CommandError?

    /// Every out-of-date asset, sources first. Writes nothing.
    static func list(_ registry: CommandRegistry, _ context: CommandContext) async throws -> [OutdatedAsset] {
        let project = try context.requireProject(), all = await project.assets()
        let byID = Dictionary(all.map { ($0.id, $0) }) { first, _ in first }, busy = try await RebuildPlan.busy(context.jobs)
        func sources(_ id: String) -> [String] { byID[id]?.origin?.sources.map(\.asset).filter { byID[$0] != nil } ?? [] }

        // Depth first, without recursion. A way back into a cycle is not followed, so every asset comes once.
        var order: [String] = [], seen = Set<String>()
        for asset in all where seen.insert(asset.id).inserted {
            var path = [(id: asset.id, left: sources(asset.id))]
            while let last = path.indices.last {
                if let next = path[last].left.popLast() {
                    if seen.insert(next).inserted { path.append((next, sources(next))) }
                } else { order.append(path.removeLast().id) }
            }
        }
        func isInCycle(_ id: String) -> Bool {
            var left = sources(id), met = Set<String>()
            while let next = left.popLast() {
                if next == id { return true }
                if met.insert(next).inserted { left += sources(next) }
            }
            return false
        }

        var found: [OutdatedAsset] = [], rebuilt = Set<String>()
        for id in order {
            guard let asset = byID[id], project.isAllowed(asset) else { continue }
            let state = try await project.state(of: asset), after = Set(sources(id)).intersection(rebuilt).sorted()
            guard state == .outOfDate || state == .current && !after.isEmpty else { continue }
            var row = OutdatedAsset(id: id, name: asset.name, kind: asset.kind, command: asset.origin?.command, follows: state == .current, after: after)
            do {
                guard !isInCycle(id) else {
                    throw CommandError("rebuild.cycle", "\(asset.name) was made from itself, through other assets.", next: "Rebuild it on its own.")
                }
                let plan = try await RebuildPlan(asset, registry: registry, project: project, busy: busy)
                if case .job(let lane) = plan.command.effect { row.job = true; row.gpu = lane == .gpu }
                let facts = try await plan.run(registry, context, dryRun: true).result
                // Some decide by their source.
                if let lane = facts["lane"]?.stringValue { row.gpu = lane == Lane.gpu.rawValue }
                row.timeLimit = facts["timeLimit"]?.doubleValue
                row.diskEstimate = facts["diskEstimate"]?.intValue
                rebuilt.insert(id)
            } catch { row.problem = CommandError(wrapping: error) }
            found.append(row)
        }
        return found
    }

    private init(id: String, name: String, kind: String, command: String?, follows: Bool, after: [String]) {
        self.id = id; self.name = name; self.kind = kind; self.command = command; self.follows = follows; self.after = after
    }
}

extension ProjectModule {
    static let ownPrefixes = ["project.", "asset.", "job."]

    /// The registry is made when a command runs, because these are part of it.
    static func rebuilding(_ modules: [any ToolModule.Type]) -> [Command] { [
        Command(name: "project.outdated", summary: "List the assets that are out of date, sources first",
                output: Schema([Field("assets", .list, "The assets in the order to rebuild them. Each has: id, name, kind, the command to run, whether it is a job and uses the gpu, timeLimit in seconds, diskEstimate in bytes, follows when it is only out of date after its sources are rebuilt, after with the ids of those sources, and problem when it can't be rebuilt")]),
                effect: .read) { _, context in
            let rows = try await OutdatedAsset.list(CommandRegistry(modules: modules), context)
            return CommandOutput(["assets": .array(try rows.map { try JSONValue(encoding: $0) })])
        },
        Command(name: "asset.rebuild", summary: "Make an asset again from its sources, in its place",
                input: Schema([Field("asset", .asset, "The asset's name or id", required: true, position: 0)]),
                output: Schema([Field("id", .string, "The asset's id, which stays"), Field("name", .string, "Its name"),
                                Field("command", .string, "The command that makes it"), Field("made", .object, "What that command answered")]),
                effect: .write) { input, context in
            let project = try context.requireProject(), registry = CommandRegistry(modules: modules)
            let asset = try await project.asset(input["asset"]?.stringValue ?? "")
            let plan = try await RebuildPlan(asset, registry: registry, project: project, busy: RebuildPlan.busy(context.jobs))
            let answer = try await plan.run(registry, context, dryRun: context.dryRun)
            return CommandOutput(["id": .string(asset.id), "name": .string(asset.name), "command": .string(plan.command.name), "made": answer.result],
                                 outputs: answer.outputs, job: answer.job, warnings: answer.warnings)
        },
    ] }
}

/// The project as the command of a rebuild sees it: what it adds takes the old content's place. It can change nothing else.
private struct RebuildProject: ReplacingProject {
    let base: any ProjectAccess
    let target: Asset
    private let replaced = Flag()
    init(base: any ProjectAccess, target: Asset) { self.base = base; self.target = target }
    private final class Flag: Sendable { let isSet = Mutex(false) }

    var isReplaced: Bool { replaced.isSet.withLock { $0 } }
    var refused: CommandError {
        CommandError("rebuild.notInPlace", "\(target.name) can't be rebuilt in its place: its command makes or changes something else.", next: "Make a new one from its source.")
    }

    var root: URL { base.root }
    /// The old one doesn't take the name away from the new one.
    func assets() async -> [Asset] {
        await base.assets().map { asset in
            guard asset.id == target.id else { return asset }
            var own = asset
            own.name = asset.id
            return own
        }
    }
    func asset(_ reference: String) async throws -> Asset { try await base.asset(reference) }
    func state(of asset: Asset) async throws -> AssetState { try await base.state(of: asset) }
    func url(of asset: Asset) -> URL { base.url(of: asset) }
    func isAllowed(_ asset: Asset) -> Bool { base.isAllowed(asset) }
    func stagingFolder() async throws -> URL { try await base.stagingFolder() }
    func history() async -> [ProjectStep] { await base.history() }

    func add(staged: URL, name: String, kind: String, tool: String, origin: Origin?, caller: Caller) async throws -> Asset {
        guard let base = base as? any ReplacingProject, !isReplaced, kind == target.kind, tool == target.tool,
              staged.pathExtension.lowercased() == (target.path as NSString).pathExtension.lowercased() else { throw refused }
        let asset = try await base.replace(target.id, ifStill: target.sha256, staged: staged, origin: origin, caller: caller)
        replaced.isSet.withLock { $0 = true }
        return asset
    }

    func link(_ file: URL, name: String, kind: String, tool: String, origin: Origin?, caller: Caller) async throws -> Asset { throw refused }
    func allowLink(_ id: String, file: URL, caller: Caller, dryRun: Bool) async throws -> Asset { throw refused }
    func replace(_ id: String, staged: URL, origin: Origin?, caller: Caller) async throws -> Asset { throw refused }
    func replace(_ id: String, ifStill expected: String, staged: URL, origin: Origin?, caller: Caller) async throws -> Asset { throw refused }
    func rename(_ id: String, to name: String, caller: Caller) async throws -> Asset { throw refused }
    func remove(_ id: String, caller: Caller) async throws { throw refused }
    func acceptOutsideChange(_ id: String, caller: Caller) async throws -> Asset { throw refused }
    func undo(by caller: Caller) async throws -> String? { throw refused }
    func redo(by caller: Caller) async throws -> String? { throw refused }
    func publishExport(staged: URL, profile: String, name: String) async throws -> [OutputFile] { throw refused }
    func publishExport(_ items: [(staged: URL, name: String)], profile: String) async throws -> [OutputFile] { throw refused }
}

/// The same for jobs: the one that is asked for carries the asset it replaces. The job center decides about the approval, and nothing here can give it.
private struct RebuildJobs: JobAccess {
    let base: any JobAccess
    let target: Asset
    func enqueue(_ request: JobRequest) async throws -> JobStatus {
        guard let base = base as? any ReplacingJobs, request.resultKind == target.kind, request.tool == target.tool else {
            throw CommandError("rebuild.notInPlace", "\(target.name) can't be rebuilt in its place: its command makes or changes something else.", next: "Make a new one from its source.")
        }
        return try await base.enqueue(request, replacing: JobReplacement(asset: target.id, sha256: target.sha256))
    }
    func jobs() async throws -> [JobStatus] { try await base.jobs() }
    func job(_ id: Int) async throws -> JobStatus { try await base.job(id) }
    func cancel(_ id: Int) async throws -> JobStatus { throw Self.refused }
    func approve(_ id: Int) async throws -> JobStatus { throw Self.refused }
    private static let refused = CommandError("approval.personOnly", "Only a person may approve a job.")
}
