import Foundation
import GTCore
import NeuralMotionStudioKit
import Synchronization

extension MotionModule {
    static let train = Command(
        name: "motion.train", summary: "Train small networks that replace the motion database, on the CPU. It can be stopped but not resumed",
        input: Schema([Field("motion", .asset, "The motion project", required: true, position: 0),
                       Field("name", .string, "Name of the new run; the project's name if left out"),
                       Field("conditioned", .bool, "Use the conditioned fit; the project's own setting if left out")]),
        output: Schema([Field("frames", .int, "Frames it learns from"), Field("conditionedFit", .bool, "Which fit is used"),
                        Field("timeLimit", .number, "Seconds before it is stopped"), Field("diskEstimate", .int, "Bytes needed")]),
        // The work is on the CPU, but only this lane waits for approval.
        effect: .job(.gpu)
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["motion"]?.stringValue, kinds: [kindID])
        guard state != .changedOutside else {
            throw CommandError("asset.changedOutside", "\"\(asset.name)\" was changed by another program.", next: "Accept the outside change first.")
        }
        let name = try plainName(input["name"]?.stringValue ?? asset.name, "name")
        guard await !project.isTaken(name, kind: runKind) else {
            throw CommandError("asset.exists", "There is already a motion run named \"\(name)\".", next: "Pass --name with another name.")
        }
        var motion = try MotionFile(url).project.withoutHistory
        if let conditioned = input["conditioned"]?.boolValue { motion.conditionedFit = conditioned }
        let frame: StageFrame
        do { frame = try Engine.stage(motion, page: 2, mode: 0, time: 0, session: MotionCache()) } catch {
            throw CommandError("motion.cannotTrain", "\"\(asset.name)\" cannot be trained: \(error.localizedDescription)", next: "Run motion.check on it.")
        }
        guard frame.count >= 7 else {
            throw CommandError("motion.cannotTrain", "\"\(asset.name)\" has only \(frame.count) frames. Training needs at least 7.", next: "Add a longer clip.")
        }
        // Generous: a stopped run is lost, so the limit only catches a run that hangs. The fit uses at most 2048 poses.
        let timeLimit = 900 + Double(frame.count) / 20
        // The database and the networks, in the job's folder and then in the project.
        let disk = 2 * frame.count * (128 + 64 * frame.joints.count) + 40_000_000
        let result: JSONValue = .object(["frames": .int(frame.count), "conditionedFit": .bool(motion.conditionedFit),
                                         "timeLimit": .number(timeLimit), "diskEstimate": .int(disk)])
        var warnings = stateWarnings(asset, state) + ["Training can be stopped but not resumed. Stopping loses the run."]
        guard !context.dryRun else { return CommandOutput(result, warnings: warnings) }
        // The asset's id, so a later rename does not break it.
        let settings: JSONValue = .object(Rights.kept(from: asset.origin?.settings)
            .merging(["motion": .string(asset.id), "name": .string(name), "conditioned": .bool(motion.conditionedFit)]) { $1 })
        let job = try await context.requireJobs().enqueue(JobRequest(
            command: "motion.train", input: settings, lane: .gpu, caller: context.caller,
            sources: [AssetSource(asset: asset.id, sha256: asset.sha256, role: "motion", content: try assetKinds[0].contentHash(of: url))],
            timeLimit: timeLimit, diskEstimate: disk, resultName: name, resultKind: runKind, tool: toolID))
        if job.state == .waitingForApproval { warnings.append("Job \(job.id) waits for a person's approval.") }
        return CommandOutput(result, job: job.id, warnings: warnings)
    }

    /// Runs inside the worker, with the calls behind the tool's Train and Export pages. The library fits once and reuses it.
    static func runTraining(_ run: JobRun) async throws -> JobResult {
        guard !run.isStopping() else { throw CancellationError() }
        guard let source = run.sources["motion"] else {
            throw CommandError("job.badRequest", "The job names no motion project.", next: "Start the training again.")
        }
        let file = try MotionFile(source)
        var project = file.project
        project.conditionedFit = run.request.input["conditioned"]?.boolValue ?? project.conditionedFit
        let started = Date(), session = MotionCache(), gate = TrainingGate(), extras = JobExtras(run)
        let folder = run.output.appending(path: "\(run.request.resultName).\(MotionRun.fileExtension)")
        do {
            var record = try TrainingRecord(project: project)
            project = project.withoutHistory
            let last = Mutex(0.0)
            record.report = try Engine.train(project, session: session) { fraction, title, sample in
                if run.isStopping() { throw CancellationError() }
                var metrics: [String: JSONValue] = [:]
                if let sample {
                    gate.append(sample)
                    metrics = ["network": .string(sample.name), "step": .int(sample.step), "error": .number(sample.value)]
                }
                // The tool's own stages can step back a little.
                let progress = last.withLock { $0 = max($0, 0.9 * min(1, fraction)); return $0 }
                run.report(progress, title, .object(metrics))
            }
            record.samples = gate.samples
            record.state = .completed
            record.fraction = 1

            run.report(0.92, "Writing the networks", .object([:]))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            project["learned"] = 1
            try Engine.exportChoice(project, name: "Model", to: folder.appending(path: MotionRun.modelName), session: session)
            try JSONEncoder().encode(record).write(to: folder.appending(path: MotionRun.recordName))
            // Last of what a run needs, so a folder without it is never taken for a finished one.
            let rights = file.rights(run.request.input)
            let manifest = MotionRun.Manifest(name: file.project.name, conditionedFit: project.conditionedFit, commercialUse: rights.commercialUse, licenses: rights.licenses)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
            try encoder.encode(manifest).write(to: folder.appending(path: MotionRun.manifestName))

            // The run is complete from here on.
            let networks = folder.appending(path: MotionRun.networksName), metrics = folder.appending(path: MotionRun.metricsName), learned = project
            extras.write("The folder with the separate networks", to: networks) { try Engine.exportChoice(learned, name: "Networks", to: networks, session: session) }
            extras.write("The list of training steps", to: metrics) { try record.metricsJSONL().write(to: metrics) }
        } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("motion.trainingFailed", "Training failed: \(error.localizedDescription)", next: "Run motion.check, or look at the job's log.")
        }
        let seconds = Date().timeIntervalSince(started)
        run.log(String(format: "Done in %.1f s", seconds))
        run.report(1, "Done", .object([:]))
        return JobResult(file: folder, result: extras.result(["facts": try MotionRun(folder).facts, "seconds": .number(seconds)]))
    }
}

/// A finished run: a folder with files in the tool's own formats, and a small manifest of ours.
struct MotionRun {
    static let fileExtension = "motionrun"
    static let modelName = "Model.\(Engine.outputExtension)", networksName = "Networks", metricsName = "metrics.jsonl"
    /// The entry that the tool keeps in a project's run history. The editor can add it to the project.
    static let recordName = "Record.json"
    static let manifestName = "Run.json"
    /// The file of each format. A run can end without the networks and the list of steps.
    static let files = ["nmotion": modelName, "networks": networksName, "metrics": metricsName]
    func has(_ format: String) -> Bool { Self.files[format].map { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) } ?? false }

    struct Manifest: Codable {
        var format = "gametools.motionrun", version = 1
        var tool = Studio.cli, toolVersion = Studio.version
        let name: String
        let conditionedFit: Bool
        let commercialUse: CommercialUse
        let licenses: [PartLicense]
    }
    let folder: URL
    let manifest: Manifest
    let record: TrainingRecord

    init(_ folder: URL) throws {
        self.folder = folder
        guard let data = try? Data(contentsOf: folder.appending(path: Self.manifestName)), let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.format == "gametools.motionrun", manifest.version == 1,
              let saved = try? Data(contentsOf: folder.appending(path: Self.recordName)), let record = try? JSONDecoder().decode(TrainingRecord.self, from: saved),
              record.valid, record.state == .completed,
              let model = try? FileHandle(forReadingFrom: folder.appending(path: Self.modelName)), (try? model.read(upToCount: 4)) == Data("NMOT".utf8) else {
            throw CommandError("motion.unreadable", "\(folder.lastPathComponent) is not a finished training run.", next: "Make one with motion.train.")
        }
        self.manifest = manifest
        self.record = record
    }

    var facts: JSONValue {
        .object(["name": .string(manifest.name), "conditionedFit": .bool(manifest.conditionedFit), "samples": .int(record.samples.count),
                 "commercialUse": .string(manifest.commercialUse.rawValue), "report": .object(record.report.mapValues(JSONValue.number))])
    }
}
