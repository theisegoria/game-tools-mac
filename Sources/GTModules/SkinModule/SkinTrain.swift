import Foundation
import GTCore
import StudioKit

extension SkinModule {
    static let train = Command(
        name: "skin.train", summary: "Train the correction for the skin's one joint and one axis. It can be stopped but not resumed",
        input: Schema([
            Field("skin", .asset, "The skin project to train", required: true, position: 0),
            Field("name", .string, "Name of the new training; the project's name if left out"),
            Field("elastic", .bool, "Also make the model with elastic contacts", default: false),
            Field("cloth", .bool, "Also make the corrected body cache, a full cycle at 60 Hz, which can be large", default: false),
        ]),
        output: Schema([Field("timeLimit", .number, "Seconds before it is stopped"), Field("diskEstimate", .int, "Bytes needed")]),
        // The tool trains on the CPU. Only this lane waits for approval, so training uses it.
        effect: .job(.gpu)
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["skin"]?.stringValue, kinds: [kindID])
        guard state != .changedOutside else {
            throw CommandError("asset.changedOutside", "Another program changed \(asset.name).", next: "Accept the change first.")
        }
        let name = try plainName(input["name"]?.stringValue ?? asset.name, "name")
        guard await !project.isTaken(name, kind: trainingKind) else {
            throw CommandError("asset.exists", "There is already a training named \"\(name)\".", next: "Pass --name with another name.")
        }
        let elastic = input["elastic"]?.boolValue ?? false, cloth = input["cloth"]?.boolValue ?? false
        let hash = try FileHash.sha256(of: url), skin = try SkinFile(url).project
        if skin.guardedTraining, skin["selfContact"] > 0.5 {
            throw CommandError("skin.cannotTrain", "guardedTraining and selfContact cannot be used together.", next: "Set one of them to false.")
        }
        // Builds the lattice, so a mesh that can't be used is refused before anyone has to approve it.
        let vertices: Int
        do { vertices = try Engine.stage(skin, page: 0, mode: 0, time: 0).metrics.first { $0.0 == "Vertices" }.flatMap { Int($0.1) } ?? 0 } catch {
            throw CommandError("skin.cannotTrain", "\"\(asset.name)\" cannot be trained: \(error.localizedDescription)", next: "Run skin.check on it.")
        }
        // Generous: a stopped run is lost, so the limit only catches a run that hangs. Converged poses take much longer.
        let timeLimit: Double = skin.guardedTraining ? 14_400 : 3600
        let frames = max(2, Int((skin["period"] * 60).rounded()))
        let disk = 20_000_000 + vertices * 2000 + (elastic ? 30_000_000 + vertices * 1000 : 0) + (cloth ? frames * vertices * 12 : 0)
        let result: JSONValue = .object(["timeLimit": .number(timeLimit), "diskEstimate": .int(disk)])
        var warnings = stateWarnings(asset, state) + ["Training can be stopped but not resumed. Stopping loses the run."]
        guard !context.dryRun else { return CommandOutput(result, warnings: warnings) }
        let settings = Rights.kept(from: asset.origin?.settings).merging(["name": .string(name), "elastic": .bool(elastic), "cloth": .bool(cloth)]) { $1 }
        let job = try await context.requireJobs().enqueue(JobRequest(
            command: "skin.train", input: .object(settings), lane: .gpu, caller: context.caller,
            sources: [AssetSource(asset: asset.id, sha256: hash, role: "skin")],
            timeLimit: timeLimit, diskEstimate: disk, resultName: name, resultKind: trainingKind, tool: toolID))
        if job.state == .waitingForApproval { warnings.append("Job \(job.id) waits for a person's approval.") }
        return CommandOutput(result, job: job.id, warnings: warnings)
    }

    /// Runs inside the worker: the tool's own training, evaluation and exports, from one fit.
    static func runTraining(_ run: JobRun) async throws -> JobResult {
        guard let source = run.sources["skin"] else { throw CommandError("job.sourceMissing", "The skin project is missing.") }
        @Sendable func stop() throws { if run.isStopping() { throw CancellationError() } }
        try stop()
        let manifest = SkinTraining.Manifest(elastic: run.request.input["elastic"]?.boolValue ?? false, cloth: run.request.input["cloth"]?.boolValue ?? false)
        let project = try SkinFile(source).project, plain = project.withoutHistory, extras = JobExtras(run)
        let folder = run.output.appending(path: "\(run.request.resultName).\(SkinTraining.fileExtension)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            var record = try TrainingRecord(project: project)
            let gate = TrainingGate()
            record.report = try Engine.train(plain) { progress, step, sample in
                try stop()
                if let sample { gate.append(sample) }
                run.report(0.9 * progress, step, sample.map { .object([$0.name: .number($0.value)]) } ?? .object([:]))
            }
            record.samples = gate.samples
            record.fraction = 1
            record.state = .completed
            run.report(0.9, "Writing the files", .object([:]))
            func write(_ format: String) throws {
                let export = SkinTraining.exports[format]!
                try Engine.exportChoice(plain, name: export.tool, to: folder.appending(path: export.path))
            }
            try write("nskinmodel")
            var trained = project
            trained.record(record)
            try trained.encoded().write(to: folder.appending(path: SkinTraining.projectName))
            try JSONValue(encoding: manifest).data(pretty: true).write(to: folder.appending(path: SkinTraining.manifestName))
            // The training is complete from here on. The tool keeps the model it has just trained, so none of the others trains again.
            func place(_ format: String) -> URL { folder.appending(path: SkinTraining.exports[format]!.path) }
            extras.write("The animation as glTF", to: place("gltf")) { try write("gltf") }
            extras.write("The animation as GLB, which the preview needs too,", to: place("glb")) { try write("glb") }
            if manifest.elastic { extras.write("The model with elastic contacts", to: place("elastic")) { try write("elastic") } }
            if manifest.cloth { extras.write("The corrected body cache", to: place("cloth")) { try write("cloth") } }
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: folder)
            throw CancellationError()
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw CommandError("skin.trainingFailed", "Training failed: \(error.localizedDescription)", next: "Run skin.check, or change the settings and train again.")
        }
        run.report(1, "Done", .object([:]))
        return JobResult(file: folder, result: extras.result(["facts": facts(try openTraining(folder))]))
    }
}
