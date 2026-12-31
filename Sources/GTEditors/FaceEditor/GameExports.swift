import Foundation
import StudioKit
import Synchronization

/// Face Animation Studio's save panels.
let savePanels: [String: SavePanelUse] = [
    "Editor.swift save": .game,
    "Controls.swift handleStyle": .game,
    // How a game closes the lips and eyelids of the sample head S-11.
    "Editor.swift saveProfile": .noCommand,
    // Eye targets, which this tool reads again.
    "GazeKeyControls.swift export": .personal,
    // The tool's window for iPhone takes.
    "CaptureViewer.swift save": .unused,
]

/// The fields of `face.export` for this panel.
@MainActor func gameExport(_ panel: NSSavePanel) -> [String: String]? {
    guard panel.place != "Controls.swift handleStyle" else { return ["format": "facestyle"] }
    var fields = ["format": String(panel.nameFieldStringValue.split(separator: ".").last ?? "")]
    guard let export = panel.choice as? RigExport else { return fields }
    // Without the head's file the form can't know what to write, so the tool's own panel stays.
    guard let file = rigFile(export.rig) else { return nil }
    switch file.lastPathComponent {
    case "S11.glb" where export.rig.supportsS11Contact: fields["head"] = "s11"
    case "Sorrel.gltf": fields["head"] = "sorrel"
    default: fields["rig"] = file.path
    }
    if export.rig.supportsS11Contact {
        fields["lipContact"] = export.fit.lips ? "fitted" : "source"
        fields["blinkContact"] = export.fit.blinks ? "fitted" : "source"
    }
    return fields
}

/// The build gives this to the panel when the export is the animated head and not the mask. See targets/face.yml.
struct RigExport {
    let rig: FaceRig, fit: S11Fit
    init?(_ rig: FaceRig?, _ fit: S11Fit) {
        guard let rig else { return nil }
        (self.rig, self.fit) = (rig, fit)
    }
}

/// The tool forgets which file a head came from. The build has it open heads with this function. See targets/face.yml.
func openRig(_ url: URL) throws -> FaceRig {
    let rig = try FaceRig(contentsOf: url)
    rigFiles.withLock { files in
        files.removeAll { $0.rig == nil }
        files.append(RigFileName(rig: rig, url: url))
    }
    return rig
}
private struct RigFileName { weak var rig: FaceRig?; let url: URL }
private let rigFiles = Mutex<[RigFileName]>([])
func rigFile(_ rig: FaceRig) -> URL? { rigFiles.withLock { $0.first { $0.rig === rig }?.url } }

/// The build adds these constants when it changes the tool's files, so this doesn't compile when that step is skipped.
let changedToolFiles = [
    faceViewportIsChanged, faceEditorIsChanged, playbackIsChanged, alignmentSheetIsChanged, reactionControlsAreChanged,
]
