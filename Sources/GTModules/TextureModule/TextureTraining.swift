import Foundation
import GTCore
import NeuralTextureKit

extension TextureModule {
    static let train = Command(
        name: "texture.train", summary: "Train a neural texture from a material. It can be stopped but not resumed",
        input: Schema([
            Field("material", .asset, "The material", required: true, position: 0),
            Field("name", .string, "Name of the new texture; the material's name if left out"),
            Field("length", .choice(TrainingLength.allCases.map(\.rawValue)), "How long to train", default: "standard"),
            Field("preset", .choice(QualityPreset.allCases.map(\.rawValue)), "Quality against file size", default: "quality"),
            Field("seed", .int, "Start value; the same seed gives the same start", default: 1, range: 0...9_007_199_254_740_991),
            Field("maxSize", .int, "Train at this width at most", range: 16...8192),
            Field("backend", .choice(["auto", "gpu", "cpu"]), "What to train on; cpu is slower and gives the same file every time", default: "auto"),
            Field("steps", .int, "Exact number of steps, in place of length", range: 1...1_000_000),
        ]),
        output: Schema([Field("steps", .int, "Training steps"), Field("size", .int, "Width it trains at"), Field("fileBytes", .int, "Size of the finished file"),
                        Field("timeLimit", .number, "Seconds before it is stopped"), Field("diskEstimate", .int, "Bytes needed"), Field("memoryBytes", .int, "Memory needed")]),
        effect: .job(.gpu)
    ) { input, context in
        let project = try context.requireProject()
        let (material, folder, state) = try await project.asset(input["material"]?.stringValue, kinds: [materialKind])
        guard state != .changedOutside else {
            throw CommandError("asset.changedOutside", "\"\(material.name)\" was changed by another program.", next: "Accept the outside change first.")
        }
        let name = try plainName(input["name"]?.stringValue ?? material.name, "name")
        guard await !project.isTaken(name, kind: kindID) else {
            throw CommandError("asset.exists", "There is already a neural texture named \"\(name)\".", next: "Pass --name with another name.")
        }
        let plan = try TrainingPlan(folder: folder, input: input)
        let result: JSONValue = .object([
            "name": .string(name), "steps": .int(plan.settings.steps), "size": .int(plan.size), "fileBytes": .int(plan.fileBytes),
            "timeLimit": .number(plan.timeLimit), "diskEstimate": .int(plan.diskEstimate), "memoryBytes": .int(plan.memory.totalBytes),
        ])
        var warnings = stateWarnings(material, state) + ["Training can be stopped but not resumed. Stopping loses the run."]
        guard !context.dryRun else { return CommandOutput(result, warnings: warnings) }
        var settings = input
        if case .object(var o) = input {
            // The asset's id, so a later rename does not break it.
            o["material"] = .string(material.id)
            settings = .object(o.merging(rights(ofMaterial: material, at: folder).settings) { $1 })
        }
        let job = try await context.requireJobs().enqueue(JobRequest(
            command: "texture.train", input: settings, lane: .gpu, caller: context.caller,
            sources: [AssetSource(asset: material.id, sha256: material.sha256, role: "material")],
            timeLimit: plan.timeLimit, diskEstimate: plan.diskEstimate, resultName: name, resultKind: kindID, tool: toolID))
        if job.state == .waitingForApproval { warnings.append("Job \(job.id) waits for a person's approval.") }
        return CommandOutput(result, job: job.id, warnings: warnings)
    }

    /// Runs inside the worker. Same calls, in the same order, as `neural-texture train`.
    static func runTraining(_ run: JobRun) async throws -> JobResult {
        guard let folder = run.sources["material"] else {
            throw CommandError("job.badRequest", "The job names no material.", next: "Start the training again.")
        }
        run.report(0, "Reading the maps", .object([:]))
        let plan = try TrainingPlan(folder: folder, input: run.request.input)
        let target: MaterialTarget
        do {
            // The CLI names the model after the folder. Doing the same keeps the files identical.
            target = try MaterialImporter.makeTarget(name: folder.lastPathComponent, sources: plan.sources, sizeLimit: plan.sizeLimit)
        } catch {
            throw CommandError("texture.unreadableMaterial", "The material cannot be read: \(error.localizedDescription)", next: "Run texture.scan on it.")
        }
        guard !run.isStopping() else { throw CancellationError() }
        run.log("Memory: \(plan.memory.summary)")
        let model: NeuralTextureModel, trainer: NeuralTextureTrainer, started = Date()
        do {
            trainer = try NeuralTextureTrainer(target: target, settings: plan.settings)
            run.log("Training \(target.size) × \(target.size), \(target.layout.roles.count) channels, \(plan.settings.steps) steps of \(plan.settings.batch), seed \(plan.settings.seed), on \(trainer.backendName)")
            // Every 25 steps, as the CLI. This is also how often a stop is noticed.
            model = try trainer.train(reportEvery: 25) { p in
                let left = p.elapsed / max(p.fraction, 1e-6) - p.elapsed
                run.report(0.95 * p.fraction, "Step \(p.step) of \(p.steps)", .object([
                    "step": .int(p.step), "steps": .int(p.steps), "loss": .number(p.loss), "secondsLeft": .number(left.rounded()),
                ]))
                return run.isStopping() ? .stop : .proceed
            }
        } catch {
            throw CommandError("texture.trainingFailed", "Training failed: \(error.localizedDescription)", next: "Try a smaller --max-size, or look at the job's log.")
        }
        // A stopped run still returns a half-trained model. It must never become an asset. One that got to the last step is complete.
        guard trainer.step == plan.settings.steps else { throw CancellationError() }
        let seconds = Date().timeIntervalSince(started)
        run.report(0.95, "Measuring quality", .object([:]))
        let file = run.output.appending(path: "\(run.request.resultName).\(NTEXFormat.fileExtension)")
        try FileManager.default.createDirectory(at: run.output, withIntermediateDirectories: true)
        try NTEXFormat.write(model, to: file)
        // Measure what was written, not what was in memory.
        let saved = try self.model(at: file)
        let report = QualityReport.measure(model: saved, against: target)
        run.log(String(format: "Done in %.1f s, mean PSNR %.2f dB", seconds, report.meanPSNR()))
        run.report(1, "Done", .object(["meanPSNR": .number(report.meanPSNR())]))
        return JobResult(file: file, result: .object(quality(report).merging([
            "facts": facts(saved), "seconds": .number(seconds), "steps": .int(trainer.step), "backend": .string(trainer.backendName),
        ]) { $1 }))
    }
}

/// Settings and cost of a run, worked out from the map files' headers before anything is loaded.
struct TrainingPlan {
    let sources: [ChannelSource]
    let sizeLimit: Int?
    let size: Int
    let settings: TrainingSettings
    let memory: TrainingMemoryPlan
    let fileBytes: Int
    let timeLimit: Double
    /// The file twice (job folder, then project) and room for the log.
    var diskEstimate: Int { 2 * fileBytes + 4_000_000 }

    init(folder: URL, input: JSONValue) throws {
        sources = try TextureModule.sources(in: folder)
        sizeLimit = input["maxSize"]?.intValue
        let assigned = sources.filter { !$0.claims.isEmpty }
        let extents = assigned.compactMap { TextureImage.extent(of: $0.url) }
        let problem: String? = if assigned.isEmpty { "it has no usable maps" }
            else if let p = ChannelSource.problem(in: assigned) { p.localizedDescription }
            else if extents.count < assigned.count { "a map cannot be read" }
            else if extents.allSatisfy({ max($0.0, $0.1) < NeuralTextureModel.minimumSize }) { "its maps are smaller than \(NeuralTextureModel.minimumSize) pixels" }
            else { nil }
        if let problem { throw CommandError("texture.notTrainable", "This material cannot be trained: \(problem)", next: "Run texture.scan on it.") }
        size = MaterialImporter.trainingSize(for: extents, limit: sizeLimit)

        guard let length = TrainingLength(rawValue: input["length"]?.stringValue ?? "standard"),
              let preset = QualityPreset(rawValue: input["preset"]?.stringValue ?? "quality") else {
            throw CommandError("usage.badChoice", "Unknown length or preset.", next: "Run: gametools texture train --help")
        }
        let backend: TrainingBackend = switch input["backend"]?.stringValue { case "gpu": .gpu; case "cpu": .cpu; default: .automatic }
        var s = TrainingSettings(density: preset.density, quality: length, size: size, backend: backend)
        s.hiddenWidth = preset.hiddenWidth
        if let steps = input["steps"]?.intValue { s.steps = steps }
        if let seed = input["seed"]?.intValue { s.seed = UInt64(max(0, seed)) }
        settings = s

        let layout = ChannelLayout(roles: assigned.flatMap(\.roles))
        memory = TrainingMemoryPlan(size: size, outputs: layout.outputs, settings: s)
        guard memory.fits() else {
            throw CommandError("texture.tooLarge", "Training at \(size) pixels needs more memory than this Mac can spare.", next: "Pass --max-size \(size / 2).")
        }
        // Header, channel table, name and checksum come on top of the payload.
        fileBytes = SizeTarget.payloadBytes(size: size, layout: layout, density: s.density, hiddenWidth: s.hiddenWidth) + 4096
        timeLimit = Self.timeLimit(settings: s)
    }

    /// Generous: a stopped run is lost, so the limit only catches a run that hangs or crawls.
    static func timeLimit(settings: TrainingSettings) -> Double {
        let samples = Double(settings.steps) * Double(settings.batch) * Double(settings.hiddenWidth) / 32
        let perSecond = settings.backend.resolved == .gpu ? slowGPU : slowCPU
        return (120 + samples / perSecond).rounded(.up)
    }
    static let slowGPU = 2_000_000.0, slowCPU = 20_000.0
}
