import Foundation
import GTCore
import TerrainStudioKit

extension TerrainModule {
    static let train = Command(
        name: "terrain.train", summary: "Train a network that estimates erosion. It can be stopped but not resumed",
        input: Schema([
            Field("name", .string, "Name of the new model", required: true, position: 0),
            Field("network", .choice(["unet", "small"]), "unet trains on the GPU; small is fitted on the CPU and always gives the same model", default: "unet"),
            Field("steps", .int, "Training steps for unet; 64 if left out", range: 1...2048),
        ]),
        output: Schema([Field("network", .string, "Which network"), Field("timeLimit", .number, "Seconds before it is stopped"), Field("diskEstimate", .int, "Bytes needed")]),
        // Only this lane waits for approval, so both networks use it.
        effect: .job(.gpu)
    ) { input, context in
        let project = try context.requireProject()
        let name = try plainName(input["name"]?.stringValue ?? "", "name")
        let network = input["network"]?.stringValue ?? "unet"
        var settings: [String: JSONValue] = ["name": .string(name), "network": .string(network)]
        if network == "unet" { settings["steps"] = .int(input["steps"]?.intValue ?? 64) } else if input["steps"]?.intValue != nil {
            throw CommandError("usage.notUsed", "The small network has a fixed number of steps.", next: "Leave --steps out, or pass --network unet.")
        }
        guard await !project.isTaken(name, kind: modelKind) else {
            throw CommandError("asset.exists", "There is already a model named \"\(name)\".", next: "Pass --name with another name.")
        }
        // Generous: a stopped run is lost, so the limit only catches a run that hangs.
        let timeLimit = 300 + 2 * Double(settings["steps"]?.intValue ?? 0), disk = 20_000_000
        let result: JSONValue = .object(["network": .string(network), "timeLimit": .number(timeLimit), "diskEstimate": .int(disk)])
        var warnings = ["Training can be stopped but not resumed. Stopping loses the run."]
        guard !context.dryRun else { return CommandOutput(result, warnings: warnings) }
        let job = try await context.requireJobs().enqueue(JobRequest(
            command: "terrain.train", input: .object(settings), lane: .gpu, caller: context.caller, sources: [],
            timeLimit: timeLimit, diskEstimate: disk, resultName: name, resultKind: modelKind, tool: toolID))
        if job.state == .waitingForApproval { warnings.append("Job \(job.id) waits for a person's approval.") }
        return CommandOutput(result, job: job.id, warnings: warnings)
    }

    /// Runs inside the worker: the tool's own `train-unet` or `train` command, which gives the same file and report.
    /// The tool trains in one call. A stop is noticed after it, or the worker ends itself.
    static func runTraining(_ run: JobRun) async throws -> JobResult {
        guard !run.isStopping() else { throw CancellationError() }
        let small = run.request.input["network"]?.stringValue == "small"
        try FileManager.default.createDirectory(at: run.output, withIntermediateDirectories: true)
        let file = run.output.appending(path: "\(run.request.resultName).terrainmodel")
        let steps = run.request.input["steps"]?.intValue ?? 64
        run.report(0.05, small ? "Fitting the small network" : "Training for \(steps) steps", .object([:]))
        let report: String
        do { report = try Engine.run(small ? ["train", "--out", file.path] : ["train-unet", "--out", file.path, "--steps", String(steps)]) } catch {
            throw CommandError("terrain.trainingFailed", "Training failed: \(error.localizedDescription)", next: "Look at the job's log.")
        }
        // The model is on disk and complete, so a stop that comes now no longer matters.
        run.log(report)
        let extras = JobExtras(run), facts = try modelFacts(file)
        var measured = JSONValue.null
        do { measured = try JSONDecoder().decode(JSONValue.self, from: Data(report.utf8)) } catch { extras.missing("The tool's report on the training", error) }
        run.report(1, "Done", .object([:]))
        return JobResult(file: file, result: extras.result(["facts": facts, "report": measured]))
    }

    /// Checks a model file with the same rules as the tool, which only does so when it uses one.
    static func modelFacts(_ url: URL) throws -> JSONValue {
        struct UNet: Decodable { let version: Int; let kernels: [Data]; let losses: [Float] }
        struct Small: Decodable { let version: Int; let projection, output: [Double]; let bias: Double }
        if let data = try? Data(contentsOf: url) {
            if let model = try? JSONDecoder().decode(UNet.self, from: data), model.version == 1, model.kernels.count == 15,
               (1...2048).contains(model.losses.count),
               model.kernels.allSatisfy({ $0.count % 4 == 0 && $0.withUnsafeBytes { $0.bindMemory(to: Float.self).allSatisfy { abs($0) < 100 } } }) {
                return .object(["network": "unet", "parameters": .int(model.kernels.reduce(0) { $0 + $1.count / 4 }), "steps": .int(model.losses.count),
                                "lastLoss": .number(Double(model.losses.last ?? 0))])
            }
            if let model = try? JSONDecoder().decode(Small.self, from: data), model.version == 1, model.projection.count == 144, model.output.count == 12,
               (model.projection + model.output + [model.bias]).allSatisfy({ abs($0) <= 100 }) {
                return .object(["network": "small", "parameters": .int(model.projection.count + model.output.count + 1)])
            }
        }
        throw CommandError("terrain.unreadable", "\(url.lastPathComponent) is not a terrain model.", next: "Make one with terrain.train.")
    }
}
