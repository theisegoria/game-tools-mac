/// Haptic Composer's save panels. "Bake Library…" has a sheet for its choices; the build lets it open our form instead. See targets/haptic.yml.
let savePanels: [String: SavePanelUse] = [
    // A library goes to `haptic.export`. A single pattern, trigger clip or drive clip has no command.
    "Editor.swift save": .game,
    "Bench.swift body": .noCommand,
    // A library of chosen materials and patterns, without contacts.
    "ProfileSheet.swift bake": .noCommand,
    "CalibrationSheet.swift destination": .personal,
    "ContactSequenceSheet.swift export": .personal,
]

/// The fields of `haptic.export` for this panel.
@MainActor func gameExport(_ panel: NSSavePanel) -> [String: String]? {
    panel.nameFieldStringValue.hasSuffix(".tactilelibrary") ? [:] : nil
}

/// The build adds these constants when it changes the tool's files, so this doesn't compile when that step is skipped.
let changedToolFiles = [hapticEditorIsChanged]
