import MetalKit

@MainActor enum MTKViewBox {
    static func make() -> MTKView {
        let view = MTKView()
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.depthStencilPixelFormat = .depth32Float
        return view
    }
}
