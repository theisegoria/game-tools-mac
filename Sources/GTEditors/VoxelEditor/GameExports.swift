import StudioKit

/// Voxel Octree Baker's save panels.
let savePanels: [String: SavePanelUse] = [
    // The octree goes to `voxel.export`. A pair for rays, a stream over an older one and a recipe have no command.
    "Editor.swift save": .game,
    "EngineExportSheet.swift chooseDestination": .game,
    // Scene.svo with baked light.
    "IrradianceSheet.swift save": .noCommand,
    "TerrainRouteSheet.swift chooseDestination": .noCommand,
    // The boxes that one cut removed, as a mesh.
    "EditImpactSheet.swift exportCells": .noCommand,
    "EditImpactSheet.swift save": .personal,
    // Logs of cuts, which only this tool reads. This panel stays AppKit's own. See targets/voxel.yml.
    "Controls.swift choose": .personal,
    "CompareViewsSheet.swift save": .personal,
    "SurfaceCoverageSheet.swift save": .personal,
    // An item of the tool's menu bar.
    "Theme.swift convertSource": .unused,
]

/// The fields of `voxel.export` for this panel.
@MainActor func gameExport(_ panel: NSSavePanel) -> [String: String]? {
    if panel.place.hasPrefix("EngineExportSheet") {
        switch panel.choice as? EngineOutput {
        case .occluders(let cap): return ["format": "occluders", "cap": String(cap)]
        case .density(let factor, let occupancy): return ["format": "density", "factor": String(factor), "occupancy": String(occupancy)]
        case .farfield(let level, let merged): return ["format": "farfield", "level": String(level), "merge": String(merged)]
        case nil: return nil
        }
    }
    // Only the plain octree comes without a message.
    return panel.message == nil && panel.nameFieldStringValue.hasSuffix("." + Engine.outputExtension) ? ["format": "svo"] : nil
}

/// The build adds these constants when it changes the tool's files, so this doesn't compile when that step is skipped.
let changedToolFiles = [
    voxelViewportIsChanged, voxelEditorIsChanged, voxelControlsAreChanged, voxelExportSheetIsChanged,
    surfaceInstrumentIsChanged, excavationSheetIsChanged, routeSheetIsChanged,
]
