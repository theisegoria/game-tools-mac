import Foundation
import GTCore
import TerrainStudioKit

/// For project.export: the same files as terrain.export writes with its default settings.
extension TerrainModule: ExportingModule {
    static let endings = ["terrain": ".\(Engine.outputExtension)", "maps": " Maps", "traversal": " Traversal"]

    public static let exporters = [AssetExporter(kind: kindID, formats: ["source", "terrain", "maps", "traversal"]) { request in
        let terrain = try TerrainFile(request.source).project
        if let ending = endings[request.format] {
            try write(terrain, request.asset, format: request.format, to: request.folder.appending(path: request.name + ending))
        } else {
            try request.copySource()
        }
        // The landscape is the person's own work, and only they know its terms.
        return ExportResult(warnings: locationWarning(terrain, request.format).map { ["\(request.asset.name): \($0)"] } ?? [], data: convention(terrain, request.format))
    }]

    /// The maps are grids seen from above, so no axis is up, and the mesh is glTF. Only the positions of plants and rocks have Y up.
    static func convention(_ terrain: Project, _ format: String) -> DataConvention? {
        guard endings[format] != nil else { return nil }
        let hasPlants = (terrain.scatterLayers ?? []).contains(where: \.enabled)
        return DataConvention(upAxis: format == "terrain" && hasPlants ? .y : nil, units: .m)
    }

    static func locationWarning(_ terrain: Project, _ format: String) -> String? {
        terrain.gridReference == nil ? nil : format == "source" ? "The file includes this map's location." : "The manifest includes this map's location."
    }

    /// The tool's own export. The limits are its defaults: a slope of 35 percent and water 450 mm deep.
    static func write(_ terrain: Project, _ asset: Asset, format: String, to folder: URL, mesh: TerrainMesh = TerrainMesh(side: 65, binary: false),
                      grade: Int = 35, depth: Int = 450) throws {
        do {
            switch format {
            case "maps": try EngineExport.export(terrain, to: folder)
            case "traversal": try GameplayMaps(snapshot: TraversalSnapshot(project: terrain), grade: grade, depth: depth).export(to: folder)
            default: try Engine.export(terrain, to: folder, mesh: mesh)
            }
        } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("terrain.cannotExport", "\"\(asset.name)\" cannot be exported: \(error.localizedDescription)", next: "Run terrain.check on it.")
        }
    }
}
