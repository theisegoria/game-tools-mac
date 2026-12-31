import AppKit
import GTCore
import HapticEditor
import HapticModule
import TerrainEditor
import TerrainModule
import VoxelEditor
import VoxelModule

// No window, no Dock icon, and it can't come to the front.
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
app.run()
