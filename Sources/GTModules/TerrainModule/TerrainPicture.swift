import Foundation
import GTCore
import TerrainStudioKit

extension TerrainModule {
    static let views = ["shaded", "surface", "rivers", "wetness", "strata"]

    /// A PNG from the tool's own shaded landform picture, or from the colors of its map. No larger than `maxPixel`.
    static func picture(_ project: Project, view: String, maxPixel: Int, quick: Bool = false) throws -> Data {
        var pixels: Data, side: Int
        do {
            if view == "shaded", project.input == nil {
                let shaded = try LandformPreview(project: project, shape: project.sourceLandform)
                (pixels, side) = (shaded.pixels, shaded.side)
            } else {
                var project = project
                // The same switches as the editor's overlays. Rivers and protected ground are drawn unless they are set to 0.
                for (overlay, on) in [("flow", view == "rivers"), ("wet", view == "wetness"), ("strata", view == "strata"), ("protection", false)] {
                    project.values["overlay." + overlay] = on ? 1 : 0
                }
                let colors = try Engine.preview(project, mode: quick ? 0 : 5, time: 0.25).mapColors
                side = Int(Double(colors.count).squareRoot())
                pixels = Data(capacity: colors.count * 4)
                for color in colors {
                    for k in 0..<3 { pixels.append(UInt8((min(1, max(0, color[k])) * 255).rounded())) }
                    pixels.append(255)
                }
            }
            return try PreviewPicture.png(rgba: pixels, side: side, maxPixel: maxPixel)
        } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("terrain.cannotPreview", "This landscape has no picture: \(error.localizedDescription)", next: "Run terrain.check on it.")
        }
    }

    static func savePreview(_ png: Data, label: String, _ project: any ProjectAccess) throws -> OutputFile { try PreviewFiles.save(png, label: label, project) }
}
