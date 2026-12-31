import CompanionFormat
import Foundation
import StudioKit
import UniformTypeIdentifiers

// As in ToolBridge.swift: a name declared here wins over the imported one, so the tool's views use these without a change.
// The tool trains as soon as a file opens. Here training is `light.bake`, a job that waits for approval,
// so the editor only shows finished bakes and asks for new ones.

/// The tool's engine without its training.
enum Engine {
    typealias Tool = StudioKit.Engine

    static let controls = Tool.controls, outputExtension = Tool.outputExtension
    static func byteCount(_ project: Project) -> Int { Tool.byteCount(project) }

    /// The scene, or its traced samples. This trains nothing.
    static func scenePreview(_ project: Project, coverage: Bool, cpuReference: Bool = false) throws -> Comparison {
        Comparison(try Tool.scenePreview(project, coverage: coverage, cpuReference: cpuReference))
    }

    /// From a finished bake, so `began` is never called. `retrain` is the person's Start Run button; it asks for a bake when there is none.
    static func comparison(_ project: Project, retrain: Bool, mark: Bool, cpuReference: Bool = false, profileGPU: Bool = false,
                           render: Bool = true, progress: @escaping @Sendable (Int, Float) -> Void, began: () -> Void = {}) throws -> Comparison {
        guard let bake = BakeShelf.shared.bake(for: project, cpuReference: cpuReference, gpuTiming: profileGPU) else {
            guard BakeShelf.shared.canAsk else { throw StudioError(String(localized: "This project has no finished bake. Make one with light.bake.")) }
            guard retrain else { throw StudioError(String(localized: "This project has no finished bake. Choose Train, then Start Run.")) }
            Task { @MainActor in LightEditorHost.ask(project) }
            throw StudioError(String(localized: "A bake was requested. The result appears here when it is finished."))
        }
        guard !cpuReference || bake.manifest.cpuReference else {
            throw StudioError(String(localized: "This bake has no CPU reference. Make one with light.bake and its cpuReference option."))
        }
        guard !profileGPU || bake.manifest.gpuTiming else {
            throw StudioError(String(localized: "This bake has no GPU timing. Make one with light.bake and its gpuTiming option."))
        }
        var mix = try BakeShelf.shared.field(bake).mix(project, cpuReference: cpuReference, mark: mark, render: render)
        if !profileGPU { for i in mix.results.indices { mix.results[i].gpu = nil } }
        return Comparison(mix, bake: bake, request: .init(project: project, mark: mark, cpuReference: cpuReference, profileGPU: profileGPU))
    }

    /// The same bytes as the tool's own export, copied from the finished bake.
    static func export(_ project: Project, to url: URL) throws {
        guard ![Studio.projectExtension, LightNames.fileExtension].contains(url.pathExtension.lowercased()) else {
            throw StudioError(String(localized: "Choose a field file with the .nlight extension."))
        }
        guard let bake = BakeShelf.shared.bake(for: project) else {
            throw StudioError(String(localized: "This project has no finished bake. Make one with light.bake."))
        }
        let field = try Data(contentsOf: bake.url.appending(path: LightBake.fieldName))
        let names = LightNames.sidecar(for: url), had = FileManager.default.fileExists(atPath: names.path)
        // Refuses to replace a names file that says something else.
        try LightNames.writeSidecar(for: project, beside: url)
        do { try field.write(to: url, options: .atomic) } catch {
            if !had { try? FileManager.default.removeItem(at: names) }
            throw error
        }
    }

    /// The tool notes which of its own kept trainings were exported. A bake is a job's result here, so there is nothing to note.
    static func markExported(_ project: Project) {}
    static func markDoorExported(_ project: Project) {}

    /// Only the tool's own launch check calls this, and it never runs here.
    static func preview(_ project: Project, mode: Int, time: Double) throws -> StudioKit.Preview { throw StudioError("Not available in Game Tools.") }
}

/// The parts of the tool's comparison that its editor shows.
struct Comparison: Sendable {
    struct Request: Equatable, Sendable {
        let project: Project
        let mark, cpuReference, profileGPU: Bool
    }
    let surfaces: [Mesh]
    let results: [StudioKit.Measurement]
    let extent: Float
    let count, sceneTriangles, heldOutCount: Int
    let wallSamples: [WallSample]
    private let request: Request?
    private let bake: LightBake?

    init(_ tool: StudioKit.Comparison) {
        (surfaces, results, extent, count) = (tool.surfaces, tool.results, tool.extent, tool.count)
        (sceneTriangles, heldOutCount, wallSamples) = (tool.sceneTriangles, tool.heldOutCount, tool.wallSamples)
        (request, bake) = (nil, nil)
    }
    init(_ mix: BakedField.Mix, bake: LightBake, request: Request) {
        (surfaces, results, extent, count) = (mix.surfaces, mix.results, mix.extent, mix.samples)
        (sceneTriangles, heldOutCount, wallSamples) = (mix.sceneTriangles, mix.heldOut, mix.walls)
        (self.request, self.bake) = (request, bake)
    }

    func matches(_ project: Project, mark: Bool, cpuReference: Bool, profileGPU: Bool) -> Bool {
        request == Request(project: project, mark: mark, cpuReference: cpuReference, profileGPU: profileGPU)
    }

    /// The bake's own folder. Its report was measured with the gains of that moment, so it is only right for those.
    func exportComparison(to url: URL) throws {
        guard let bake, let request, !request.cpuReference, LightBake.gains(bake.project) == LightBake.gains(request.project) else {
            throw StudioError(String(localized: "This report belongs to other gains or another reference. Bake again, then export."))
        }
        try FileManager.default.copyItem(at: bake.folder, to: url)
    }
}

/// The door study trains three fields. `light.bake --what door` does it as a job. A value of this type can't exist.
struct DoorBake: Sendable {
    private let none: Never
    init(_ project: Project, openDegrees: Double = 90) throws {
        throw StudioError(String(localized: "The door study trains new fields. Make it with light.bake and what set to door."))
    }
    static func baked(_ project: Project, retrain: Bool = false, began: () -> Void = {}) throws -> DoorBake { try DoorBake(project) }
    var patchBytes: Int { switch none {} }
    var fieldBytes: Int { switch none {} }
    var openError: Double? { switch none {} }
    var dedicatedError: Double? { switch none {} }
    func preview(weight: Double, latent: Bool) throws -> Comparison { switch none {} }
    func export(to url: URL) throws { switch none {} }
}

/// As above, for `light.bake --what states`. The sheet still edits groups and poses.
struct GeometryBake: Sendable {
    typealias MeasuredOverlap = StudioKit.GeometryBake.MeasuredOverlap
    typealias EndpointComparison = StudioKit.GeometryBake.EndpointComparison
    private let none: Never
    init(_ project: Project, study: Bool = true, corrections: Bool = false, refineEndpoints: Bool = false, balanceEndpoints: Bool = false,
         conditionDecoder: Bool = false, jointCorrections: Bool = false, progress: @Sendable (Int, Int) -> Void = { _, _ in }) throws {
        throw StudioError(String(localized: "Baking poses trains new fields. Apply your changes, then use light.bake with what set to states."))
    }
    var bytes: Data { switch none {} }
    var correctionBytes: Data? { switch none {} }
    var correctionVersion: Int? { switch none {} }
    var jointFitPoses: Int? { switch none {} }
    var measuredOverlaps: [MeasuredOverlap] { switch none {} }
    var endpointComparisons: [EndpointComparison] { switch none {} }
    var endpointNames: [String] { switch none {} }
    var groups: [LightStateGroup] { switch none {} }
    var passesEndpointChecks: Bool { switch none {} }
    var patchSizes: [Int] { switch none {} }
    var endpointChecks: [Bool?] { switch none {} }
    var overlapCount: Int { switch none {} }
    var baseBytes: Int { switch none {} }
    var requestedConditioning: Bool { switch none {} }
    var decoderPose: String? { switch none {} }
    var baseFittedMSE: Double? { switch none {} }
    var baseDedicatedMSE: Double? { switch none {} }
    var baseMeetsTarget: Bool? { switch none {} }
    func preview(weights: [Float], latent: Bool = false, corrected: Bool = false) throws -> Comparison { switch none {} }
    func inspectPose(weights: [Float]) throws -> PoseInspection { switch none {} }
    func export(to url: URL) throws { switch none {} }
}

// The tool's iPhone pairing is left out: it opens a network service and keeps a key in the Keychain.
// The photo comparison only needs these two names from it.
enum PhoneInbox {
    static let inbox: URL? = nil
}
extension UTType {
    static let lightReferenceCapture = UTType(importedAs: CaptureBundle.format)
}
