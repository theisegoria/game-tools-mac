import Foundation
import GTCore
import NeuralMotionStudioKit

/// The formats of a motion project, and those of a finished run. Every file comes from the tool's own library.
extension MotionModule: ExportingModule {
    /// What comes after the asset's name. Folders are named as in the tool's editor.
    static let endings = [
        "nmotion": ".nmotion", "nmotiondb": ".nmotiondb", "nmguide": ".nmguide", "nmclock": ".nmclock", "nbref": ".nbref",
        "glb": " Animation clips", "bvh": " BVH clips", "cloth": " Pose arrays", "runtime": " Runtime",
        "networks": " Networks", "metrics": ".metrics.jsonl",
    ]
    static let motionFormats = ["nmotion", "nmotiondb", "nmguide", "nmclock", "nbref", "glb", "bvh", "cloth", "runtime"]
    static let runFormats = ["nmotion", "networks", "metrics"]

    public static let exporters = [
        AssetExporter(kind: kindID, formats: ["source"] + motionFormats) { request in
            let file = try MotionFile(request.source)
            var warnings: [String] = []
            if let ending = endings[request.format] {
                // One project with this switch must not stop the export of all the others.
                if request.format == "nmotion", needsTraining(file.project) { warnings.append(databaseOnly) }
                try write(file.project, request.asset, format: request.format, to: request.folder.appending(path: request.name + ending))
            } else {
                try request.copySource()
            }
            let rights = request.format == "runtime" ? runtimeRights : file.rights(request.asset.origin?.settings)
            return ExportResult(warnings: warnings.map { "\(request.asset.name): \($0)" }, commercialUse: rights.commercialUse, licenses: rights.licenses,
                                data: convention(request.format))
        },
        AssetExporter(kind: runKind, formats: ["source"] + runFormats) { request in
            let run = try MotionRun(request.source)
            var warnings: [String] = []
            if request.format == "source" { try request.copySource() } else if run.has(request.format) {
                try write(run, format: request.format, to: request.folder.appending(path: request.name + endings[request.format]!))
            } else {
                // One missing extra must not stop the export of everything else.
                warnings = ["this run ended without its \(request.format), so it was left out."]
            }
            return ExportResult(warnings: warnings.map { "\(request.asset.name): \($0)" },
                                commercialUse: run.manifest.commercialUse, licenses: run.manifest.licenses, data: convention(request.format))
        },
    ]
    static let runtimeRights = Rights([PartLicense(part: "\(Studio.name) runtime", license: "Apache-2.0")], commercialUse: .yes)

    static let databaseOnly = "\"Export learned\" is on, but learned weights only come from motion.train. The .nmotion file holds the motion database, which needs no training."
    static func needsTraining(_ project: Project) -> Bool { project["learned"] > 0.5 }

    /// Y up, and meters but for BVH, where centimeters are usual and nothing in the file says it.
    static func convention(_ format: String) -> DataConvention? {
        switch format {
        case "nmotion", "nmotiondb", "nmguide", "nbref", "cloth": .yUpMeters
        case "bvh": DataConvention(upAxis: .y, units: .cm)
        default: nil
        }
    }

    static func write(_ project: Project, _ asset: Asset, format: String, to url: URL) throws {
        var project = project.withoutHistory
        project["learned"] = 0   // Only motion.train trains.
        func choice(_ name: String) throws { try Engine.exportChoice(project, name: name, to: url, session: MotionCache()) }
        do {
            switch format {
            case "nmotion": try choice("Model")
            case "nmotiondb": try choice("Database")
            case "nmguide": try choice("StanceGuide")
            case "nmclock": try choice("FootClock")
            case "nbref": try choice("Biped")
            case "cloth": try choice("Cloth")
            case "glb": try ClipExport.write(project, format: .glb, to: url)
            case "bvh": try ClipExport.write(project, format: .bvh, to: url)
            case "runtime":
                guard let runtime = runtimeFolder() else {
                    throw CommandError("motion.runtimeMissing", "The runtime files were not found.", next: "Install Game Tools again.")
                }
                try Engine.copyRuntime(runtime, to: url)
            default: throw CommandError("usage.badChoice", "\(format) is not a format of a motion project.")
            }
        } catch let error as CommandError { throw error } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("motion.cannotExport", "\"\(asset.name)\" cannot be exported as \(format): \(error.localizedDescription)", next: "Run motion.check on it.")
        }
    }

    static func write(_ run: MotionRun, format: String, to url: URL) throws {
        guard run.has(format) else {
            throw CommandError("motion.notInRun", "The run \(run.folder.lastPathComponent) ended without its \(format).", next: "Run motion.train again to get them.")
        }
        try FileManager.default.copyItem(at: run.folder.appending(path: MotionRun.files[format]!), to: url)
    }

    private final class Anchor {}
    /// The C and Swift files the tool ships: inside the app, or beside the command or the tests. Other studios have a Runtime folder too, so ours is one level down.
    static func runtimeFolder() -> URL? {
        let own = Bundle(for: Anchor.self), program = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        return [Bundle.main.resourceURL, own.resourceURL, own.bundleURL.deletingLastPathComponent(), program, program?.appending(path: "../Resources").standardizedFileURL]
            .compactMap { $0?.appending(path: "MotionRuntime/Runtime", directoryHint: .isDirectory) }
            .first { FileManager.default.fileExists(atPath: $0.appending(path: "nmotion_runtime.h").path) }
    }
}
