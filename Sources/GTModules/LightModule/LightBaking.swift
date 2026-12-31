import Foundation
import GTCore
import StudioKit

extension LightModule {
    static let bake = Command(
        name: "light.bake", summary: "Bake a scene's indirect light into a small network. It can be stopped but not resumed",
        input: Schema([
            Field("light", .asset, "The light project", required: true, position: 0),
            Field("name", .string, "Name of the new bake; the project's name if left out"),
            Field("what", .choice(LightBake.What.allCases.map(\.rawValue)), "field is the light field; states adds the project's moving parts; door is the tool's door study", default: "field"),
            Field("cpuReference", .bool, "Also trace the reference on the CPU; field only", default: false),
            Field("gpuTiming", .bool, "Also time each decoder on the GPU; field only", default: false),
            Field("fit", .choice(["standard", "refine", "balance", "condition"]), "How to fit each pose; states only"),
            Field("corrections", .choice(["none", "pairs", "joint"]), "Fit a correction file for overlapping poses; states only"),
            Field("degrees", .number, "How far the door opens, in degrees; door only", range: 0...90),
        ]),
        output: Schema([Field("samples", .int, "Light samples"), Field("fieldBytes", .int, "Size of one field"),
                        Field("timeLimit", .number, "Seconds before it is stopped"), Field("diskEstimate", .int, "Bytes needed")]),
        // Tracing uses the GPU, and only this lane waits for approval.
        effect: .job(.gpu)
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["light"]?.stringValue, kinds: [kindID])
        guard state != .changedOutside else {
            throw CommandError("asset.changedOutside", "\"\(asset.name)\" was changed by another program.", next: "Accept the outside change first.")
        }
        let name = try plainName(input["name"]?.stringValue ?? asset.name, "name")
        guard await !project.isTaken(name, kind: bakeKind) else {
            throw CommandError("asset.exists", "There is already a bake named \"\(name)\".", next: "Pass --name with another name.")
        }
        let plan = try BakePlan(try LightFile(url).project, input: input)
        let result: JSONValue = .object([
            "name": .string(name), "what": .string(plan.manifest.what.rawValue), "samples": .int(plan.samples),
            "fieldBytes": .int(plan.fieldBytes), "timeLimit": .number(plan.timeLimit), "diskEstimate": .int(plan.diskEstimate),
        ])
        var warnings = stateWarnings(asset, state) + ["A bake can be stopped but not resumed. Stopping loses the run."]
        guard !context.dryRun else { return CommandOutput(result, warnings: warnings) }
        var settings = input
        // The asset's id, so a later rename does not break it.
        if case .object(var o) = input { o["light"] = .string(asset.id); settings = .object(o.merging(Rights.kept(from: asset.origin?.settings)) { $1 }) }
        let job = try await context.requireJobs().enqueue(JobRequest(
            command: "light.bake", input: settings, lane: .gpu, caller: context.caller,
            sources: [AssetSource(asset: asset.id, sha256: asset.sha256, role: "light")],
            timeLimit: plan.timeLimit, diskEstimate: plan.diskEstimate, resultName: name, resultKind: bakeKind, tool: toolID))
        if job.state == .waitingForApproval { warnings.append("Job \(job.id) waits for a person's approval.") }
        return CommandOutput(result, job: job.id, warnings: warnings)
    }

    /// Runs inside the worker, with the tool's own library calls. The tool notices a stop through the task's cancellation.
    static func runBake(_ run: JobRun) async throws -> JobResult {
        guard let source = run.sources["light"] else {
            throw CommandError("job.badRequest", "The job names no light project.", next: "Start the bake again.")
        }
        let project = try LightFile(source).project
        let plan = try BakePlan(project, input: run.request.input), extras = JobExtras(run)
        var manifest = plan.manifest
        let files = FileManager.default
        try files.createDirectory(at: run.output, withIntermediateDirectories: true)
        // The tool copies its decoders into every bake. Find out now, not after the training.
        let trial = files.temporaryDirectory.appending(path: "gametools-\(UUID().uuidString)")
        defer { try? files.removeItem(at: trial) }
        do { try Engine.exportDecoders(to: trial) } catch {
            throw CommandError("light.decoderMissing", "The decoder files that belong to every bake were not found.", next: "Install Game Tools again.")
        }
        let folder = run.output.appending(path: "\(run.request.resultName).\(LightBake.fileExtension)")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try project.encoded().write(to: folder.appending(path: LightBake.projectName))
        let output = folder.appending(path: LightBake.folder(manifest.what))
        let started = Date()
        do {
            switch manifest.what {
            case .field:
                try bakeField(project, &manifest, folder: folder, output: output, run, extras)
            case .states:
                let steps = Double(max(1, plan.steps))
                let states = try GeometryBake(project, corrections: manifest.corrections != "none", refineEndpoints: manifest.fit == "refine",
                                              balanceEndpoints: manifest.fit == "balance", conditionDecoder: manifest.fit == "condition",
                                              jointCorrections: manifest.corrections == "joint") { done, _ in
                    run.report(0.9 * min(1, Double(done) / steps), "Fitting pose \(done)", .object(["poses": .int(done)]))
                }
                try states.export(to: output)
                if !states.passesEndpointChecks { run.log("Some poses miss the tool's error target. See States/Report.json.") }
            case .door:
                run.report(0.1, "Fitting the door", .object([:]))
                try DoorBake(project, openDegrees: manifest.degrees).export(to: output)
            }
        } catch is CancellationError { throw CancellationError() } catch let error as CommandError { throw error } catch {
            throw CommandError("light.bakeFailed", "The bake failed: \(error.localizedDescription)", next: "Run light.check, or look at the job's log.")
        }
        // The bake is on disk and complete, so a stop that comes now no longer matters.
        try finish(manifest, in: folder)
        let bake = try LightBake(folder)
        if bake.isWhole {
            do { _ = try BakedField(bake) } catch { extras.note("The bake cannot be shown in the editor: \(error.localizedDescription)") }
        }
        run.log(String(format: "Done in %.1f s", Date().timeIntervalSince(started)))
        run.report(1, "Done", .object([:]))
        return JobResult(file: folder, result: extras.result(["facts": facts(bake), "seconds": .number(Date().timeIntervalSince(started))]))
    }

    /// Written once the main result is there, so a folder without it is never taken for a finished bake.
    private static func finish(_ manifest: LightBake.Manifest, in folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        try encoder.encode(manifest).write(to: folder.appending(path: LightBake.manifestName), options: .atomic)
    }

    /// The same calls as the tool's Export Comparison, `train` and `sample`. The library trains once and keeps the result for the second call.
    private static func bakeField(_ project: Project, _ manifest: inout LightBake.Manifest, folder: URL, output: URL, _ run: JobRun, _ extras: JobExtras) throws {
        run.report(0, "Tracing light", .object([:]))
        guard !run.isStopping() else { throw CancellationError() }
        let epochs = Int(project["epochs"])
        let comparison = try Engine.comparison(project, retrain: false, mark: false, profileGPU: manifest.gpuTiming, render: false) { epoch, loss in
            run.report(0.85 * Double(epoch) / Double(max(1, epochs)), "Epoch \(epoch) of \(epochs)",
                       .object(["epoch": .int(epoch), "epochs": .int(epochs), "loss": .number(Double(loss))]))
        }
        run.report(0.86, "Writing the field", .object([:]))
        try Engine.export(project, to: folder.appending(path: LightBake.fieldName))
        // What a game loads is complete from here on.
        try finish(manifest, in: folder)
        run.report(0.88, "Writing the comparison", .object([:]))
        extras.write("The comparison with other methods, which also holds the decoders,", to: output) { try comparison.exportComparison(to: output) }
        let source = folder.appending(path: LightBake.projectName).path
        let rows = folder.appending(path: LightBake.rowsName), cpuRows = folder.appending(path: LightBake.cpuRowsName)
        extras.write("The list of light samples, which the editor needs to show the bake,", to: rows) { _ = try Engine.run(["sample", source, "--out", rows.path]) }
        if manifest.cpuReference {
            run.report(0.92, "Tracing the CPU reference", .object([:]))
            manifest.cpuReference = extras.write("The reference traced on the CPU", to: cpuRows) { _ = try Engine.run(["sample", source, "--cpu", "--out", cpuRows.path]) }
        }
    }
}

/// What a bake needs, worked out without tracing or training.
struct BakePlan {
    let manifest: LightBake.Manifest
    let samples: Int
    let fieldBytes: Int
    /// Poses to fit, for progress.
    let steps: Int
    let timeLimit: Double
    let diskEstimate: Int

    init(_ project: Project, input: JSONValue) throws {
        var m = LightBake.Manifest()
        m.what = LightBake.What(rawValue: input["what"]?.stringValue ?? "field") ?? .field
        m.cpuReference = input["cpuReference"]?.boolValue ?? false
        m.gpuTiming = input["gpuTiming"]?.boolValue ?? false
        m.fit = input["fit"]?.stringValue ?? "standard"
        m.corrections = input["corrections"]?.stringValue ?? "none"
        m.degrees = input["degrees"]?.doubleValue ?? 90
        func only(_ field: String, _ given: Bool, _ what: LightBake.What) throws {
            guard given, m.what != what else { return }
            throw CommandError("usage.notUsed", "\(field) only belongs to a \(what.rawValue) bake.", next: "Leave it out, or pass --what \(what.rawValue).")
        }
        try only("cpuReference", m.cpuReference, .field)
        try only("gpuTiming", m.gpuTiming, .field)
        try only("fit", input["fit"]?.stringValue != nil, .states)
        try only("corrections", input["corrections"]?.stringValue != nil, .states)
        try only("degrees", input["degrees"]?.doubleValue != nil, .door)
        if m.what == .states, project.stateGroups == nil {
            throw CommandError("light.noStates", "This project has no moving parts.", next: "Add geometry states in the editor first.")
        }
        if m.what == .door, project.input != nil {
            throw CommandError("light.noDoor", "The door study only works in the built-in room.", next: "Use --what states for an imported scene.")
        }
        do { samples = try Engine.scenePreview(project, coverage: false).count } catch {
            throw CommandError("light.badScene", "The scene cannot be baked: \(error.localizedDescription)", next: "Run light.check on it.")
        }
        manifest = m
        fieldBytes = Engine.byteCount(project)
        let layers = Int(project["layers"]), poses = (project.stateGroups ?? []).reduce(0) { $0 + $1.variants.count }
        steps = m.fit == "condition" ? 2 * poses : poses
        let rows = samples * (6 + 3 * layers) * 4
        // The bake twice (job folder, then project) and room for decoders and the log.
        diskEstimate = 2 * ((6 + poses) * fieldBytes + (m.cpuReference ? 2 : 1) * rows + (project.input?.count ?? 0) * 2) + 8_000_000
        // Generous: a stopped run is lost, so the limit only catches a run that hangs or crawls.
        let training = Double(samples) * project["epochs"] * Double(layers + 8) / Self.slowTraining
        let tracing = Double(samples) * project["rays"] * Double(layers + 1) / Self.slowTracing
        let runs: Double = switch m.what {
        case .field: 1 + (project.stateGroups == nil ? 0 : Double(1 + 2 * poses))
        case .door: 4
        case .states: Double(1 + 4 * poses) * (m.corrections == "none" ? 1 : 4)
        }
        timeLimit = (300 + runs * (training + tracing)).rounded(.up)
    }
    static let slowTraining = 20_000.0, slowTracing = 50_000.0
}
