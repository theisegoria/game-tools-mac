import Foundation

/// Neural Motion Studio's save panels.
let savePanels: [String: SavePanelUse] = [
    "Editor.swift save": .game,
    "Editor.swift saveComparison": .personal,
    "ClipCheckView.swift save": .personal,
    "Workspace.swift saveMetrics": .personal,
    // The timing study can't exist in this editor. See ToolStandIns.swift.
    "StanceStudySheet.swift save": .unused,
    // An item of the tool's menu bar.
    "CaptureImportCommand.swift importBundle": .unused,
]

/// The fields of `motion.export` for this panel.
@MainActor func gameExport(_ panel: NSSavePanel) -> [String: String]? {
    let formats = ["Model": "nmotion", "Database": "nmotiondb", "StanceGuide": "nmguide", "FootClock": "nmclock", "Networks": "networks",
                   "Biped": "nbref", "Clips": UserDefaults.standard.string(forKey: "clipFormat") ?? "glb", "Cloth": "cloth", "Runtime": "runtime"]
    let choice = EditorRequests.front?.storage?.values["exportChoice"] as? String ?? "Model"
    return formats[choice].map { ["format": $0] }
}

/// The build adds these constants when it changes the tool's files, so this doesn't compile when that step is skipped.
let changedToolFiles = [motionViewportIsChanged, motionEditorIsChanged, motionControlsAreChanged]
