import Foundation
import GTCore
import VoxelOctreeBakerKit

extension VoxelModule {
    static let bake = Command(
        name: "voxel.bake", summary: "Bake a project into a .svo octree. A project set to use Metal waits for approval",
        input: Schema([
            Field("voxel", .asset, "The voxel project", required: true, position: 0),
            Field("name", .string, "Name of the new bake; the project's name if left out"),
            Field("format", .choice(["svo", "stream"]), "svo is one snapshot; stream has a version for each chunk and says whether it is solid", default: "svo"),
            Field("previous", .asset, "An older stream; chunks that did not change keep their version. stream only"),
        ]),
        output: Schema([Field("lane", .string, "cpu, or gpu when the project uses Metal"), Field("cells", .int, "About how many cells it will have"),
                        Field("timeLimit", .number, "Seconds before it is stopped"), Field("diskEstimate", .int, "Bytes needed")]),
        effect: .job(.cpu)
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["voxel"]?.stringValue, kinds: [kindID])
        guard state != .changedOutside else {
            throw CommandError("asset.changedOutside", "\"\(asset.name)\" was changed by another program.", next: "Accept the outside change first.")
        }
        let name = try plainName(input["name"]?.stringValue ?? asset.name, "name")
        guard await !project.isTaken(name, kind: bakeKind) else {
            throw CommandError("asset.exists", "There is already a bake named \"\(name)\".", next: "Pass --name with another name.")
        }
        let format = input["format"]?.stringValue ?? "svo"
        var settings: [String: JSONValue] = ["voxel": .string(asset.id), "name": .string(name), "format": .string(format)]
        var sources = [AssetSource(asset: asset.id, sha256: asset.sha256, role: "voxel")]
        var warnings = stateWarnings(asset, state), before = 0
        if let reference = input["previous"]?.stringValue {
            guard format == "stream" else { throw CommandError("usage.notUsed", "previous only belongs to a stream.", next: "Leave it out, or pass --format stream.") }
            let old = try await project.asset(reference, kinds: [bakeKind])
            guard old.state != .changedOutside else {
                throw CommandError("asset.changedOutside", "\"\(old.asset.name)\" was changed by another program.", next: "Accept the outside change first.")
            }
            before = try old.url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            settings["previous"] = .string(old.asset.id)
            sources.append(AssetSource(asset: old.asset.id, sha256: old.asset.sha256, role: "previous"))
        }
        let voxels = try VoxelFile(url).project, cells = try estimate(voxels)
        // Generous: a stopped bake is lost, so the limit only catches one that hangs.
        let timeLimit = 3600.0
        // The bake twice (job folder, then project), the tool's temporary files, and the log.
        let disk = 4 * ((cells ?? 4_000_000) * 24 + before) + 2 * (voxels.isOctree ? voxels.input?.count ?? 0 : 0) + 8_000_000
        let lane = voxels.metal == true ? Lane.gpu : .cpu
        let result: JSONValue = .object(["name": .string(name), "format": .string(format), "lane": .string(lane.rawValue),
                                         "cells": cells.map(JSONValue.int) ?? .null, "timeLimit": .number(timeLimit), "diskEstimate": .int(disk)])
        guard !context.dryRun else { return CommandOutput(result, warnings: warnings) }
        let job = try await context.requireJobs().enqueue(JobRequest(
            command: "voxel.bake", input: .object(settings.merging(Rights.kept(from: asset.origin?.settings)) { $1 }), lane: lane, caller: context.caller, sources: sources,
            timeLimit: timeLimit, diskEstimate: disk, resultName: name, resultKind: bakeKind, tool: toolID))
        if job.state == .waitingForApproval { warnings.append("Job \(job.id) uses the GPU, so it waits for a person's approval.") }
        return CommandOutput(result, job: job.id, warnings: warnings)
    }

    /// From the tool's coarse preview, without baking. nil when only a bake can tell.
    static func estimate(_ project: Project) throws -> Int? {
        guard !project.isTerrain, !project.isOctree else { return nil }
        let quick: Preview
        do { quick = try Engine.preview(project, mode: 0, time: 0.25) } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("voxel.cannotBake", "This project cannot be baked: \(error.localizedDescription)", next: "Run voxel.check on it.")
        }
        func value(_ key: String) -> Double? {
            quick.metrics.first { $0.0 == key }.flatMap { Double($0.1.split(separator: " ").first ?? "") }
        }
        guard let cells = value("Preview cells"), let step = value("Preview step") else { return nil }
        // A surface grows with the square of the finer grid, a filled one with its cube. No grid is wider than 1024 cells.
        let finer = min(1024.0 / 20, max(1, step / project["cell"]))
        return Int(min(1.0e9, cells * pow(finer, project.solid == true ? 3 : 2)))
    }

    /// Runs inside the worker, with the calls behind the tool's Export menu. The tool notices a stop through the task's cancellation.
    static func runBake(_ run: JobRun) async throws -> JobResult {
        guard let source = run.sources["voxel"] else {
            throw CommandError("job.badRequest", "The job names no voxel project.", next: "Start the bake again.")
        }
        let project = try VoxelFile(source).project, files = FileManager.default
        try files.createDirectory(at: run.output, withIntermediateDirectories: true)
        let file = run.output.appending(path: "\(run.request.resultName).\(Engine.outputExtension)")
        let started = Date()
        run.report(0.05, "Baking \(project.name)", .object([:]))
        guard !run.isStopping() else { throw CancellationError() }
        do {
            if run.request.input["format"]?.stringValue == "stream" {
                // The tool takes the versions from the stream it finds at its destination.
                if let previous = run.sources["previous"] { try files.copyItem(at: previous, to: file) }
                try Engine.exportStream(project, to: file)
            } else {
                try Engine.export(project, to: file)
            }
        } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("voxel.bakeFailed", "The bake failed: \(error.localizedDescription)", next: "Run voxel.check, or change cell or fit with voxel.set.")
        }
        // The bake is on disk and complete, so a stop that comes now no longer matters.
        run.report(0.9, "Checking the file", .object([:]))
        let facts = try await JobExtras.unstopped { try bakeFacts(file) }, seconds = Date().timeIntervalSince(started)
        run.log(String(format: "Done in %.1f s", seconds))
        run.report(1, "Done", .object([:]))
        return JobResult(file: file, result: .object(["facts": facts, "seconds": .number(seconds)]))
    }
}
