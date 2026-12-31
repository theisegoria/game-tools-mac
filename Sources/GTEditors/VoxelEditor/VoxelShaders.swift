import Foundation
import Metal

/// The tool's shaders, in a bundle of their own: every studio names its shaders the same, and one app has one default library.
/// The build rules in targets/voxel.yml make the tool's files call this instead of `makeDefaultLibrary()`.
func voxelShaderLibrary(_ device: any MTLDevice) -> (any MTLLibrary)? {
    guard let url = Bundle.main.url(forResource: "VoxelShaders", withExtension: "bundle"), let bundle = Bundle(url: url) else { return nil }
    return try? device.makeDefaultLibrary(bundle: bundle)
}
