import Foundation
import GTCore
import TerrainStudioCompanionFormat
import TerrainStudioKit
import Testing
@testable import TerrainModule

extension TerrainModuleTests {
    /// A made-up slope of 65 by 65 meters.
    private func scan(_ folder: CaptureFolder, _ name: String, _ mode: GroundScan.Mode = .field) throws -> URL {
        let side = 65, url = folder.url.appending(path: "\(name).groundscan", directoryHint: .isDirectory)
        let height = (0..<side * side).map { Float($0 % side) * 0.05 + Float(($0 / side) % 7) * 0.01 }
        var coverage = [UInt8](repeating: ScanRaster.Coverage.measuredHigh.rawValue, count: side * side)
        coverage[5] = ScanRaster.Coverage.filled.rawValue
        var details = GroundScan.Details(app: .init(name: "Ground Scan", version: "1", build: "1"), device: .init(model: "Synthetic1,1", systemVersion: "27.0", capabilities: []))
        details.pointCount = side * side
        try GroundScan.write(ScanRaster(side: side, cellM: mode == .field ? 1 : 0.02, height: height, coverage: coverage), mode: mode, details: details, to: url)
        return url
    }

    @Test func aGroundScanBecomesTerrain() async throws {
        let folder = try CaptureFolder(), capture = try scan(folder, "Paddock"), read = try GroundScan.read(capture)
        let made = try await checkCapture(capture, damaged: folder.damaged(capture, "height.u16"), by: TerrainModule.self, kind: "terrain", asset: "terrain")
        #expect(made.settings["capture"]?.stringValue == read.manifest.captureId)
        #expect(made.settings["side"] == 65 && made.settings["filledCells"] == 1 && made.settings["measuredCells"] == 4224)
        // The same project as the tool's own import makes, except for its name and the link.
        let output = folder.url.appending(path: "Own.terrainproject")
        try Engine.importScan(capture, to: output)
        var own = try TerrainFile(output).project
        own.name = "Taken"
        let ours = try TerrainFile(made.stored)
        #expect(ours.project == own && ours.project.input == read.heightCM && ours.history.references.isEmpty)
    }

    @Test func aPatchScanIsNotTerrain() async throws {
        let folder = try CaptureFolder(), patch = try scan(folder, "Patch", .patch), good = try scan(folder, "Good")
        try await checkCapture(good, damaged: patch, by: TerrainModule.self, kind: "terrain", asset: "terrain")
    }
}
