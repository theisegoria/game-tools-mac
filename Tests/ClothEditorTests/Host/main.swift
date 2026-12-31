import AppKit
import ClothEditor
import HapticEditor
import TerrainEditor

// No window, no Dock icon, and it can't come to the front.
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
app.run()
