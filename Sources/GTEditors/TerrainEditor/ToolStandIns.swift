import Foundation
import StudioKit

// As in ToolBridge.swift: a name declared here wins over the imported one, so the tool's views use these without a change.

/// The tool's engine without its U-Net preview, which would train on the GPU as soon as someone turned it on.
/// Training is `terrain.train`, a job that waits for approval.
enum Engine {
    typealias Tool = StudioKit.Engine

    static func supportsNeuralPreview(_ project: Project) -> Bool { false }
    /// Mode 4 is the U-Net. The erosion solver's preview takes its place.
    private static func safe(_ mode: Int) -> Int { mode == 4 ? 0 : mode }
    static func preview(_ project: Project, mode: Int, time: Double) throws -> StudioKit.Preview {
        try Tool.preview(project, mode: safe(mode), time: time)
    }
    static func preview(_ project: Project, mode: Int, time: Double, cache: inout TerrainPreviewCache) throws -> StudioKit.Preview {
        try Tool.preview(project, mode: safe(mode), time: time, cache: &cache)
    }

    // The rest is the tool's own.
    static let controls = Tool.controls, layerControls = Tool.layerControls, modes = Tool.modes
    static let inputExtensions = Tool.inputExtensions, outputExtension = Tool.outputExtension
    static let scanReferenceKind = Tool.scanReferenceKind, scanReferenceRole = Tool.scanReferenceRole
    static func volumePreview(_ project: Project) throws -> StudioKit.Preview { try Tool.volumePreview(project) }
    static func volumePreview(_ project: Project, cache: inout TerrainPreviewCache) throws -> StudioKit.Preview {
        try Tool.volumePreview(project, cache: &cache)
    }
    static func importing(_ data: Data, named name: String, into project: Project) throws -> Project {
        try Tool.importing(data, named: name, into: project)
    }
    static func export(_ project: Project, to url: URL, mesh: TerrainMesh = TerrainMesh(), replacing: Bool = false) throws {
        try Tool.export(project, to: url, mesh: mesh, replacing: replacing)
    }
    static func compareScan(_ bundle: URL, project: Project, region: [Int]?, puddles: Bool, wetMM: Int) throws -> ScanComparison {
        try Tool.compareScan(bundle, project: project, region: region, puddles: puddles, wetMM: wetMM)
    }
    static func compareScan(_ reference: HistoryReference, relativeTo file: URL, project: Project, region: [Int]?, puddles: Bool,
                            wetMM: Int) throws -> ScanComparison {
        try Tool.compareScan(reference, relativeTo: file, project: project, region: region, puddles: puddles, wetMM: wetMM)
    }
}

/// The tool's iPhone pairing is left out: it opens a network service and keeps a key in the Keychain.
/// The scan dialog only asks where to start looking.
enum PhoneInbox {
    static let inbox: URL? = nil
}
