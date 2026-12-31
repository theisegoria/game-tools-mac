import Foundation
import GTCore
import TerrainStudioCompanionFormat
import TerrainStudioKit

extension TerrainModule {
    /// A field scan from the Ground Scan iPhone app.
    public static let captures = [CaptureImporter(fileExtension: GroundScan.fileExtension, isFolder: true, kind: kindID) { capture, name, work in
        // The tool checks the scan and puts a copy beside its project. Only the project goes on, without its link to that copy.
        let output = work.appending(path: "Scan.\(Studio.projectExtension)")
        try Engine.importScan(capture, to: output) { _ in try Task.checkCancellation() }
        let copy = work.appending(path: Engine.captureFolder).appending(path: capture.lastPathComponent, directoryHint: .isDirectory)
        let manifest = try GroundScan.read(copy).manifest
        var next = try TerrainFile(output).project
        next.name = name
        let file = work.appending(path: "Import.\(Studio.projectExtension)")
        try TerrainFile(new: next).history.encoded().write(to: file, options: .withoutOverwriting)
        let scan = manifest.studio
        var settings: [String: JSONValue] = ["side": .int(scan.side), "cellMeters": .number(scan.cellM), "measuredCells": .int(scan.measuredCells), "filledCells": .int(scan.filledCells)]
        if let loop = scan.loopClosureM { settings["loopClosureMeters"] = .number(loop.vertical) }
        return CaptureResult(file: file, captureID: manifest.captureId, settings: settings, warnings:
            ["The project holds the scanned heights. The ground photo, roughness and puddles stay in \(capture.lastPathComponent), so keep it."])
    }]
}
