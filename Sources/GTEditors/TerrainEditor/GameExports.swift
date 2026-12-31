import StudioKit

/// Terrain Studio's save panels.
let savePanels: [String: SavePanelUse] = [
    "Editor.swift save": .game,
    "TraversalWorkspace.swift save": .game,
    // A water session, which only this tool reads.
    "WaterSheet.swift saveSession": .personal,
    // A terrain folder with the water of the running simulation.
    "WaterSheet.swift export": .noCommand,
    "ScanComparisonSheet.swift save": .personal,
]

/// The fields of `terrain.export` for this panel.
@MainActor func gameExport(_ panel: NSSavePanel) -> [String: String]? {
    guard panel.place.hasPrefix("Traversal") else {
        // The mesh and scene.glb were choices in the tool's panel. Our form has them.
        return ["format": panel.nameFieldStringValue.hasSuffix("." + Engine.outputExtension) ? "terrain" : "maps"]
    }
    let values = EditorRequests.front?.storage?.values ?? [:]
    return ["format": "traversal", "maxGrade": String(values["traversalGrade"] as? Int ?? 35), "maxDepth": String(values["traversalDepth"] as? Int ?? 450)]
}

/// The build adds these constants when it changes the tool's files, so this doesn't compile when that step is skipped.
let changedToolFiles = [terrainViewportIsChanged, terrainHelpIsChanged]
