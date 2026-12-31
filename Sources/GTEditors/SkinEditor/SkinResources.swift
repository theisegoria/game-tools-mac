import Foundation
import Metal

/// The tool's shaders and its Runtime folder, in a bundle of their own: every studio names its shaders the same, and one app has one
/// default library. The target's build rules make Viewport.swift and Editor.swift look here. See targets/skin.yml.
let skinResources: Bundle? = Bundle.main.url(forResource: "SkinResources", withExtension: "bundle").flatMap { Bundle(url: $0) }

func skinShaderLibrary(_ device: any MTLDevice) -> (any MTLLibrary)? {
    guard let skinResources else { return nil }
    return try? device.makeDefaultLibrary(bundle: skinResources)
}
