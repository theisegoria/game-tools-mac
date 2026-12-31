import CoreGraphics
import Foundation
import NeuralTextureKit

/// A texture beside the material it was trained from, at a size a screen can show.
struct TextureComparison: Sendable {
    let layout: ChannelLayout
    /// Width of what is held here, 1024 at most.
    let extent: Int
    let decoded: [Float]
    /// nil when the material is gone or no longer matches.
    let original: [Float]?
    let facts: Facts

    struct Facts: Sendable, Equatable {
        var size: Int
        var textureBytes: Int
        /// The material's own map files.
        var sourceBytes: Int?
        var bitsPerTexel: Double
    }

    struct Pictures: @unchecked Sendable { let decoded, original, difference: CGImage? }

    static func load(texture: URL, material: URL?) throws -> TextureComparison {
        let model = try NTEXFormat.read(texture)
        let mip = (0..<model.mips).first { model.size >> $0 <= 1024 } ?? 0
        let extent = model.size >> mip
        let decoded = model.decodeMip(mip)
        try Task.checkCancellation()
        var original: [Float]?, sourceBytes: Int?
        if let material, let sources = try? ChannelDetection.scan(folder: material).filter({ !$0.claims.isEmpty }), !sources.isEmpty {
            sourceBytes = sources.reduce(0) { $0 + bytes($1.url) }
            // Larger maps are read at 2048 at most, to spare memory; the picture shows half of that.
            if var target = try? MaterialImporter.makeTarget(name: model.name, sources: sources, sizeLimit: min(model.size, 2048)), target.layout == model.layout {
                while target.size > extent { target = target.downsampled() }
                if target.size == extent { original = target.texels }
            }
        }
        return TextureComparison(layout: model.layout, extent: extent, decoded: decoded, original: original,
                                 facts: Facts(size: model.size, textureBytes: bytes(texture), sourceBytes: sourceBytes, bitsPerTexel: model.bitsPerTexel))
    }
    private static func bytes(_ url: URL) -> Int { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }

    /// The difference is ten times stronger than it is, or nothing would be visible.
    static let gain: Float = 10

    func pictures(_ role: ChannelRole) -> Pictures {
        Pictures(decoded: picture(decoded, role), original: original.flatMap { picture($0, role) }, difference: difference(role))
    }

    private func picture(_ values: [Float], _ role: ChannelRole) -> CGImage? {
        guard let entry = layout.entry(for: role) else { return nil }
        return image { i, c in values[i * layout.outputs + entry.firstOutput + (entry.components == 3 ? c : 0)] }
    }

    /// Black is the same; brighter is further off. The largest of the parts counts.
    private func difference(_ role: ChannelRole) -> CGImage? {
        guard let original, let entry = layout.entry(for: role) else { return nil }
        let off = (0..<extent * extent).map { i -> Float in
            let at = i * layout.outputs + entry.firstOutput
            return (0..<entry.components).reduce(0) { max($0, abs(min(max(decoded[at + $1], 0), 1) - original[at + $1])) } * Self.gain
        }
        return image { i, _ in off[i] }
    }

    private func image(_ value: (Int, Int) -> Float) -> CGImage? {
        var rgba = [Float](repeating: 1, count: extent * extent * 4)
        for i in 0..<extent * extent { for c in 0..<3 { rgba[i * 4 + c] = min(max(value(i, c), 0), 1) } }
        return TextureImage.makeCGImage(rgba: rgba, width: extent, height: extent, channels: 3)
    }
}
