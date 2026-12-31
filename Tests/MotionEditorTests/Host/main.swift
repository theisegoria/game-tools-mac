import AppKit
import HapticEditor
import MotionEditor
import TerrainEditor

// No window, no Dock icon, and it can't come to the front.
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
app.run()
