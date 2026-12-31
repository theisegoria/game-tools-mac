import Foundation

/// Neural Cloth Studio's save panels. "Export Runtime…" uses an open panel; our menu asks the app instead. See EditorRoot.swift.
let savePanels: [String: SavePanelUse] = [
    "ContentView.swift exportModel": .game,
    "ContentView.swift exportUSD": .game,
    "ContentView.swift exportPointCache": .game,
    "ContentView.swift exportGLTF": .game,
    // The app saves projects itself. See targets/cloth.yml.
    "ContentView.swift save": .unused,
    "QualificationSheet.swift export": .personal,
    "ViewportExportPanels.swift image": .personal,
    "ViewportExportPanels.swift clip": .personal,
]

/// The fields of `cloth.export` for this panel.
@MainActor func gameExport(_ panel: NSSavePanel) -> [String: String]? {
    guard let format = panel.nameFieldStringValue.split(separator: ".").last.map(String.init) else { return nil }
    guard format == "pc2", let studio = ClothEditorHost.front?.model.studio, let project = studio.current?.project,
          project.sequences.indices.contains(studio.sequenceIndex) else { return ["format": format] }
    return ["format": format, "motion": project.sequences[studio.sequenceIndex].name, "pushOut": String(studio.pushOut)]
}
