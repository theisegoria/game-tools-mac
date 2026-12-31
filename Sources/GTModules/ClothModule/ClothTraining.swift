import Foundation
import GTCore
import NeuralClothKit

// How a training stops and goes on:
// - The runner writes the tool's checkpoint into its own job folder, .gametools/jobs/<number>/, every 500 steps and when it is told to stop.
//   Game Tools empties only the output folder in there, so the checkpoint stays after a cancel, the time limit, a crash or a killed worker.
// - `cloth.train <cloth> --resume <number>` asks for a new job, which waits for approval like any other. It copies the checkpoint
//   into its own folder first, so it can be resumed too, however early it stops.
// - The tool goes on with the same batches and optimizer state, so a resume changes the result no more than running twice does:
//   the GPU's rounding differs a little each time, also without a stop.
extension ClothModule {
    static let checkpointName = "checkpoint.\(NeuralClothCheckpoint.fileExtension)"
    static let checkpointInterval = 500

    static let train = Command(
        name: "cloth.train", summary: "Train the cloth on the GPU. A job that was stopped, ran out of time or crashed can be resumed",
        input: Schema([
            Field("cloth", .asset, "The cloth project to train", required: true, position: 0),
            Field("resume", .int, "Number of a stopped cloth.train job to go on from", range: 1...1e9),
            Field("name", .string, "Name of the new, trained cloth"),
            Field("minutes", .number, "Longest time it may run, in minutes. It can be resumed after that", default: 240, range: 0.05...10_080),
        ]),
        output: Schema([Field("completedSteps", .int, "Steps that are already done"), Field("totalSteps", .int, "Steps in all"),
                        Field("timeLimit", .number, "Seconds before it is stopped"), Field("diskEstimate", .int, "Bytes needed")]),
        effect: .job(.gpu)
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["cloth"]?.stringValue, kinds: [kindID])
        guard state != .changedOutside else {
            throw CommandError("asset.changedOutside", "Another program changed \"\(asset.name)\".", next: "Accept the change first.")
        }
        let file = try ClothFile(url), cloth = file.project, total = cloth.training.staticSteps + cloth.training.dynamicSteps
        if case .bones? = cloth.training.output {
            throw CommandError("cloth.cannotTrain", "\"\(asset.name)\" asks for garment bones, which the tool only tries out in memory.", next: "Set its output to morphs in Neural Cloth Studio.")
        }
        guard total > 0 else {
            throw CommandError("cloth.cannotTrain", "\"\(asset.name)\" has no training steps.", next: "Set staticSteps or dynamicSteps with cloth.set.")
        }
        let identity = try ClothFile.trainingIdentity(cloth)
        var settings: [String: JSONValue] = ["identity": .string(identity)], earlier: JobStatus?, completed = 0
        if let number = input["resume"]?.intValue {
            let job = try await context.requireJobs().job(number)
            let (checkpoint, saved) = try stopped(job, asset, identity, project)
            completed = steps(done: saved.header.phase, saved.header.step, cloth.training)
            settings["resume"] = .int(number)
            settings["checkpointSHA256"] = .string(try FileHash.sha256(of: checkpoint))
            earlier = job
        }
        // The tool's own checks and one batch on the CPU, so a cloth that can't be trained is refused before anyone has to approve it.
        let ready = GarmentCheck.run(cloth, batches: 1)
        guard ready.canTrain, let parameters = ready.dryRun?.trainableParameters else { throw failed(ready, asset) }

        let name = try plainName(input["name"]?.stringValue ?? earlier?.request.resultName ?? "\(asset.name) trained", "name")
        guard await !project.isTaken(name, kind: kindID) else {
            throw CommandError("asset.exists", "There is already a cloth project named \"\(name)\".", next: "Pass --name with another name.")
        }
        settings["name"] = .string(name)
        let minutes = input["minutes"]?.doubleValue ?? 240, timeLimit = 60 * minutes
        settings["minutes"] = .number(minutes)
        // Two checkpoints while one replaces the other, and the result in the job's folder and in the project.
        let disk = 32 * parameters + 2 * ClothFile.size(of: url) + 5_000_000
        let result: JSONValue = .object(["completedSteps": .int(completed), "totalSteps": .int(total), "timeLimit": .number(timeLimit), "diskEstimate": .int(disk)])
        var warnings = stateWarnings(asset, state) + ready.issues.filter { $0.severity == .warning }.map { "\($0.title). \($0.remedy)" }
        guard !context.dryRun else { return CommandOutput(result, warnings: warnings) }
        let job = try await context.requireJobs().enqueue(JobRequest(
            command: "cloth.train", input: .object(settings.merging(Rights.kept(from: asset.origin?.settings)) { $1 }), lane: .gpu, caller: context.caller,
            sources: [AssetSource(asset: asset.id, sha256: asset.sha256, role: "cloth", content: try assetKinds[0].contentHash(of: url))],
            timeLimit: timeLimit, diskEstimate: disk, resultName: name, resultKind: kindID, tool: toolID))
        if job.state == .waitingForApproval { warnings.append("Job \(job.id) waits for a person's approval.") }
        warnings.append("If job \(job.id) stops early, go on with: \(resumeCommand(asset.id, job.id))")
        return CommandOutput(result, job: job.id, warnings: warnings)
    }

    static func resumeCommand(_ asset: String, _ job: Int) -> String { "gametools cloth train \(asset) --resume \(job)" }

    /// The checkpoint of a job that stopped early, when this cloth can go on from it.
    private static func stopped(_ job: JobStatus, _ asset: Asset, _ identity: String, _ project: any ProjectAccess) throws -> (URL, NeuralClothCheckpoint) {
        guard job.request.command == "cloth.train" else {
            throw CommandError("usage.wrongJob", "Job \(job.id) is not a cloth training.", next: "List the jobs with job.list.")
        }
        guard job.state.isFinished else {
            throw CommandError("job.notFinished", "Job \(job.id) has not stopped yet.", next: "Stop it with job.cancel, then resume it.")
        }
        guard job.state != .done else {
            throw CommandError("cloth.alreadyTrained", "Job \(job.id) finished, so there is nothing to resume.", next: "Look at its result with job.result \(job.id).")
        }
        guard job.request.input["identity"]?.stringValue == identity else {
            throw CommandError("cloth.changed", "\"\(asset.name)\" no longer matches job \(job.id): its meshes, motions, fabric, network or training settings are different.",
                               next: "Undo the changes, or train from the start without --resume. Only the name, the step counts and learningRate may change.")
        }
        let file = project.root.appending(path: job.log).deletingLastPathComponent().appending(path: checkpointName)
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw CommandError("cloth.noCheckpoint", "Job \(job.id) stopped before it saved anything.", next: "Train from the start, without --resume.")
        }
        do { return (file, try NeuralClothCheckpoint(contentsOf: file)) } catch {
            throw CommandError("cloth.badCheckpoint", "The checkpoint of job \(job.id) cannot be read: \(text(error))", next: "Train from the start, without --resume.")
        }
    }

    /// Steps done over both phases, counted with the settings of now.
    private static func steps(done phase: TrainingPhase, _ step: Int, _ training: TrainingConfiguration) -> Int {
        phase == .statics ? min(step, training.staticSteps) : training.staticSteps + min(step, training.dynamicSteps)
    }

    // MARK: Inside the worker

    static func runTraining(_ run: JobRun) async throws -> JobResult {
        guard let source = run.sources["cloth"], let asked = run.request.sources.first(where: { $0.role == "cloth" }) else {
            throw CommandError("job.sourceMissing", "The cloth project is missing.")
        }
        if run.isStopping() { throw CancellationError() }
        let files = FileManager.default, started = Date(), extras = JobExtras(run)
        let own = run.output.deletingLastPathComponent(), checkpoint = own.appending(path: checkpointName)
        let resume = resumeCommand(asked.asset, Int(own.lastPathComponent) ?? 0)

        // A copy, because the cloth may be edited while it trains. The model goes into this copy.
        let folder = run.output.appending(path: "\(run.request.resultName).\(ClothProjectFormat.fileExtension)", directoryHint: .isDirectory)
        try files.copyItem(at: source, to: folder)
        guard try FileHash.sha256(of: folder) == asked.sha256 else {
            throw CommandError("job.sourceChanged", "The cloth changed just as the job began.", next: "Ask for a new job.")
        }
        let project = try ClothFile(folder).project, training = project.training, total = training.staticSteps + training.dynamicSteps
        var earlier: URL?
        if let number = run.request.input["resume"]?.intValue {
            let saved = own.deletingLastPathComponent().appending(path: "\(number)/\(checkpointName)")
            guard let hash = try? FileHash.sha256(of: saved), .string(hash) == run.request.input["checkpointSHA256"] else {
                throw CommandError("cloth.badCheckpoint", "The checkpoint of job \(number) is gone or has changed.", next: "Ask again, or train from the start.")
            }
            try files.copyItem(at: saved, to: checkpoint)
            earlier = checkpoint
        }
        run.log("\(total) steps. The state is saved every \(checkpointInterval) steps and when the job is stopped. If it stops early, go on with: \(resume)")

        let fit = try fit(project, checkpoint: checkpoint, resumeFrom: earlier, resume: resume, run)
        guard fit.completed >= total else {
            // When the last state could not be written, an earlier one may still be there.
            let saved = (try? NeuralClothCheckpoint(contentsOf: checkpoint)).map { steps(done: $0.header.phase, $0.header.step, training) }
            run.log("Stopped after \(fit.completed) of \(total) steps.")
            if let problem = fit.problem { run.log("The state could not be saved: \(problem)") }
            run.log(saved.map { "\($0) steps are saved. Go on with: \(resume)" } ?? "Nothing is saved, so this run cannot be resumed.")
            run.report(0.95 * Double(fit.completed) / Double(total), "Stopping",
                       .object(["completedSteps": .int(fit.completed), "savedSteps": .int(saved ?? 0), "totalSteps": .int(total), "resume": saved == nil ? .null : .string(resume)]))
            throw CancellationError()
        }

        run.report(0.95, "Comparing with plain skinning", .object([:]))
        try ClothFile.put(fit.model.encoded(), in: folder)
        var result: [String: JSONValue] = ["steps": .int(total), "loss": fit.loss.map(ClothSettings.number) ?? .null]
        // The trained cloth is complete from here on. The comparison is only a few numbers beside it.
        do {
            let measured = try ClothEvaluation.evaluate(project: project, model: fit.model, shouldContinue: { !run.isStopping() })
            if run.isStopping() { extras.missing("The comparison with plain skinning", CancellationError()) } else { result["energy"] = energy(measured) }
        } catch { extras.missing("The comparison with plain skinning", error, because: text(error)) }
        result["facts"] = facts(try ClothFile(folder))
        if let problem = fit.problem {
            extras.note("The model is finished, but the state of the training could not be saved: \(problem)")
        }
        let seconds = Date().timeIntervalSince(started)
        result["seconds"] = .number(seconds)
        run.log(String(format: "Done in %.1f s", seconds))
        run.report(1, "Done", .object([:]))
        // The model is finished. Nothing is left to resume.
        if !run.isStopping() { try? files.removeItem(at: checkpoint) }
        return JobResult(file: folder, result: extras.result(result))
    }

    /// The only place that calls the tool's trainer.
    private static func fit(_ project: ClothProject, checkpoint: URL, resumeFrom: URL?, resume: String, _ run: JobRun) throws
        -> (model: NeuralClothModel, completed: Int, loss: Float?, problem: String?) {
        let training = project.training, total = Double(training.staticSteps + training.dynamicSteps)
        do {
            run.report(0, "Preparing", .object([:]))
            let trainer = try NeuralClothTrainer(project: project)
            let model = try trainer.train(reportInterval: 25, progress: { p in
                var metrics: [String: JSONValue] = ["phase": .string(p.phase.rawValue), "step": .int(p.step), "stepsPerSecond": .number(p.stepsPerSecond.rounded())]
                for (name, value) in [("loss", p.loss), ("membrane", p.membrane), ("bending", p.bending), ("gravity", p.gravity), ("collision", p.collision),
                                      ("inertia", p.inertia), ("pinning", p.pinning)] { metrics[name] = ClothSettings.number(value) }
                if let v = p.validation { metrics["validation"] = ClothSettings.number(v) }
                // The run goes on, and tries again at the next interval.
                if let error = trainer.checkpointError { metrics["checkpointError"] = .string(text(error)) }
                let done = steps(done: p.phase, p.step, training)
                run.report(0.95 * Double(done) / total, "Step \(done) of \(Int(total))", .object(metrics))
            }, shouldContinue: { !run.isStopping() }, checkpointURL: checkpoint, checkpointInterval: checkpointInterval, resumeFrom: resumeFrom)
            return (model, steps(done: trainer.position.phase, trainer.position.step, training), trainer.reports.last?.loss, trainer.checkpointError.map(text))
        } catch NeuralClothTrainingError.nonFinite(let step, let saved, let rate) {
            throw CommandError("cloth.diverged", "The loss stopped being a number at step \(step).",
                               next: "Lower learningRate with cloth.set, to \(rate / 2) for example. " + (saved == nil ? "Then train again." : "Then go on with: \(resume)"))
        } catch {
            throw CommandError("cloth.trainingFailed", "Training failed: \(text(error))", next: "Run cloth.check on the cloth.")
        }
    }

    /// Mean energy per frame, as the tool's results show it. Less is better.
    static func energy(_ e: ClothEvaluation) -> JSONValue {
        .object(["skinned": .number(e.skinned.total), "trained": .number(e.neural.total), "frames": .int(e.frames),
                 "skinnedInsideBody": .number(Double(e.surface.skinned.insideFraction)), "trainedInsideBody": .number(Double(e.surface.neural.insideFraction))])
    }

    static func failed(_ check: GarmentCheck, _ asset: Asset) -> CommandError {
        let errors = check.issues.filter { $0.severity == .error }
        return CommandError("cloth.checkFailed", "\"\(asset.name)\" cannot be trained: " + errors.map { "\($0.title). \($0.detail)" }.joined(separator: " "),
                            next: errors.first?.remedy)
    }
}
