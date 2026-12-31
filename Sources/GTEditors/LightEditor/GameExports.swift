/// Neural Light Studio's save panels.
let savePanels: [String: SavePanelUse] = [
    "Editor.swift save": .game,
    // A bake of poses can't exist in this editor. See ToolStandIns.swift.
    "GeometryStateEditor.swift save": .unused,
    "PhotoComparisonSheet.swift export": .personal,
    "PoseInspectionSheet.swift save": .personal,
]

/// The fields of `light.export` for this panel.
@MainActor func gameExport(_ panel: NSSavePanel) -> [String: String]? {
    ["format": panel.nameFieldStringValue.hasSuffix(".nlight") ? "nlight" : "folder"]
}

/// The build adds these constants when it changes the tool's files, so this doesn't compile when that step is skipped.
let changedToolFiles = [lightViewportIsChanged]
