/// Neural Skin Studio's save panels.
let savePanels: [String: SavePanelUse] = [
    // The solver's pose goes to `skin.export` as OBJ, like the outputs of a training. The poses of the preview and of a study
    // have no command, and the runtime's source code neither.
    "Editor.swift save": .game,
    // The report, or a folder with the point loads for a game.
    "PointLoadSheet.swift save": .noCommand,
    "BlockStudySheet.swift save": .personal,
    "Workspace.swift saveMetrics": .personal,
]

/// The fields of `skin.export` for this panel.
@MainActor func gameExport(_ panel: NSSavePanel) -> [String: String]? {
    let formats = ["-reference.obj": "obj", ".nskinmodel": "nskinmodel", " Elastic Skin": "elastic", ".gltf": "gltf", ".glb": "glb", " Surface cache": "cloth"]
    return formats.first { panel.nameFieldStringValue.hasSuffix($0.key) }.map { ["format": $0.value] }
}

/// The build adds these constants when it changes the tool's files, so this doesn't compile when that step is skipped.
let changedToolFiles = [skinViewportIsChanged, skinEditorIsChanged, skinWorkspaceIsChanged, dentReleaseSheetIsChanged]
