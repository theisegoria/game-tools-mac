import Foundation
import Metal

/// The tool's shaders, in a bundle of their own: every studio names its shaders the same, and one app has one default library.
/// The target's build rule makes Viewport.swift call this instead of `makeDefaultLibrary()`.
func terrainShaderLibrary(_ device: any MTLDevice) -> (any MTLLibrary)? {
    guard let url = Bundle.main.url(forResource: "TerrainShaders", withExtension: "bundle"), let bundle = Bundle(url: url) else { return nil }
    return try? device.makeDefaultLibrary(bundle: bundle)
}
