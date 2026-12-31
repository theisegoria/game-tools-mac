import Foundation
import Metal

/// The tool's shaders, in a bundle of their own: every studio names its shaders the same, and one app has one default library.
/// The target's build rule makes Viewport.swift call this instead of `makeDefaultLibrary()`.
func faceShaderLibrary(_ device: any MTLDevice) -> (any MTLLibrary)? {
    guard let bundle = resourceBundle("FaceShaders") else { return nil }
    return try? device.makeDefaultLibrary(bundle: bundle)
}

private func resourceBundle(_ name: String) -> Foundation.Bundle? {
    Foundation.Bundle.main.url(forResource: name, withExtension: "bundle").flatMap { Foundation.Bundle(url: $0) }
}

/// A name declared here wins over Foundation's, so the tool's `Bundle.main` finds its heads in FaceResources.bundle, which
/// `face.export` reads too. The app's own resources stay free of another tool's S11.glb. Text still comes from the app.
struct Bundle: Sendable {
    static let main = Bundle()

    func url(forResource name: String, withExtension type: String) -> URL? {
        resourceBundle("FaceResources")?.url(forResource: name, withExtension: type)
    }
    func localizedString(forKey key: String, value: String?, table: String?) -> String {
        Foundation.Bundle.main.localizedString(forKey: key, value: value, table: table)
    }
}
