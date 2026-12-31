import CoreGraphics
import Foundation
import ImageIO
import simd
import UniformTypeIdentifiers

/// Draws the pictures of `<tool>.preview` on the CPU, so that a command needs no window and no GPU. PreviewFiles keeps them.
public enum PreviewPicture {
    /// Becomes the tool's own `<tool>.cannotPreview`, because only the tool can say what to do next.
    public struct Failure: LocalizedError {
        public var errorDescription: String? { "the picture could not be written." }
    }

    /// One corner of a triangle, as the tools' own meshes have it.
    public typealias Corner = (position: SIMD3<Float>, normal: SIMD3<Float>, color: SIMD3<Float>)

    /// The first view of an editor, with the camera and shading of the tools' shared Scene.metal. Three corners make a triangle, which
    /// has the normal and the color of its first corner.
    public static func studio(corners count: Int, side: Int, yaw: Float = 0, pitch: Float = 0, background: SIMD3<Float> = SIMD3(0.009, 0.013, 0.022),
                              corner: (Int) -> Corner) throws -> Data {
        func turn(_ p: SIMD3<Float>) -> SIMD3<Float> {
            guard yaw != 0 || pitch != 0 else { return p }
            let q = SIMD3(cos(yaw) * p.x + sin(yaw) * p.z, p.y, -sin(yaw) * p.x + cos(yaw) * p.z)
            return SIMD3(q.x, cos(pitch) * q.y - sin(pitch) * q.z, sin(pitch) * q.y + cos(pitch) * q.z)
        }
        let light = simd_normalize(SIMD3<Float>(-0.4, 0.75, 0.55)), half = simd_normalize(light + SIMD3(0, 0, 1)), size = Float(side)
        // x and y in pixels, z the depth the GPU compares.
        func project(_ position: SIMD3<Float>) -> SIMD3<Float> {
            let p = turn(position), w = 1 - 0.105 * p.z
            return SIMD3((p.x * 0.61 / w + 1) * size / 2, (1 - p.y * 0.61 / w) * size / 2, (0.5 - 0.18 * p.z) / w)
        }
        var canvas = Canvas(side: side, background: background)
        for t in stride(from: 0, to: count - 2, by: 3) {
            let first = corner(t)
            var n = simd_normalize(turn(first.normal))
            if n.z < 0 { n = -n }
            let diffuse = 0.48 + 0.54 * max(0, min(1, simd_dot(n, light))), shine = 0.11 * pow(max(0, min(1, simd_dot(n, half))), 30)
            try canvas.triangle(project(first.position), project(corner(t + 1).position), project(corner(t + 2).position),
                                color: simd_max(first.color, .zero) * diffuse + shine)
        }
        return try canvas.png()
    }

    /// Triangles in linear colors, the nearest on top.
    public struct Canvas {
        private let side: Int, near: Float
        private var linear: [SIMD3<Float>], depth: [Float], drawn = 0

        /// Only what lies between `near` and `far` is drawn.
        public init(side: Int, background: SIMD3<Float>, near: Float = 0, far: Float = 1) {
            self.side = side; self.near = near
            linear = Array(repeating: background, count: side * side)
            depth = Array(repeating: far, count: side * side)
        }

        /// x and y are pixels and z is a depth that is linear on the screen. `shade` is the light at each corner.
        public mutating func triangle(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, color: SIMD3<Float>, shade: SIMD3<Float>? = nil) throws {
            drawn += 1
            if drawn % 1024 == 0 { try Task.checkCancellation() }
            let area = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x), last = Float(side - 1)
            guard abs(area) > 1e-9, area.isFinite else { return }
            // Kept inside before the conversion: a corner can lie further out than an Int can count.
            func pixel(_ x: Float) -> Int { Int(max(0, min(last, x))) }
            let low = simd_min(simd_min(a, b), c), high = simd_max(simd_max(a, b), c)
            guard low.x < last + 1, low.y < last + 1, high.x > 0, high.y > 0 else { return }
            for y in pixel(low.y)...pixel(high.y) {
                for x in pixel(low.x)...pixel(high.x) {
                    let p = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                    let u = ((b.x - p.x) * (c.y - p.y) - (b.y - p.y) * (c.x - p.x)) / area
                    let v = ((c.x - p.x) * (a.y - p.y) - (c.y - p.y) * (a.x - p.x)) / area
                    guard u >= 0, v >= 0, u + v <= 1 else { continue }
                    let w = 1 - u - v, z = u * a.z + v * b.z + w * c.z
                    guard z >= near, z < depth[y * side + x] else { continue }
                    depth[y * side + x] = z
                    linear[y * side + x] = shade.map { color * (u * $0.x + v * $0.y + w * $0.z) } ?? color
                }
            }
        }

        public func png() throws -> Data {
            var pixels = Data(capacity: side * side * 4)
            for color in linear {
                for k in 0..<3 {
                    let v = max(0, min(1, color[k]))
                    pixels.append(UInt8(((v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055) * 255).rounded()))
                }
                pixels.append(255)
            }
            return try PreviewPicture.png(rgba: pixels, side: side)
        }
    }

    /// A square picture of sRGB bytes with four channels, of which the last is ignored. Made smaller if it is larger than `maxPixel`.
    public static func png(rgba: Data, side: Int, maxPixel: Int = .max) throws -> Data {
        let size = min(side, maxPixel), png = NSMutableData(), info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        guard rgba.count >= side * side * 4, let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: rgba as CFData),
              let full = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: space, bitmapInfo: info,
                                 provider: provider, decode: nil, shouldInterpolate: size < side, intent: .defaultIntent),
              let file = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else { throw Failure() }
        var image: CGImage? = full
        if size < side {
            let canvas = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info.rawValue)
            canvas?.interpolationQuality = .high
            canvas?.draw(full, in: CGRect(x: 0, y: 0, width: size, height: size))
            image = canvas?.makeImage()
        }
        guard let image else { throw Failure() }
        CGImageDestinationAddImage(file, image, nil)
        guard CGImageDestinationFinalize(file) else { throw Failure() }
        return png as Data
    }
}
