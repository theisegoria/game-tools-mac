import CoreGraphics
import Foundation
import GTCore
import GTShell
import ImageIO

/// How an asset moves on the board: the inputs for its tool's own preview command, one for each picture.
struct PlayPlan: Equatable {
    var command: String
    var inputs: [[String: JSONValue]]
    var pace: Double
    var swings = false
    /// The inputs are a color map and a normal map, and a light goes round over them.
    var isLit = false

    static let count = 12

    /// nil: this kind has only the one picture.
    static func plan(kind: String, facts: JSONValue) -> PlayPlan? {
        func steps(_ field: String, _ value: (Double) -> JSONValue) -> [[String: JSONValue]] {
            (0..<count).map { [field: value(Double($0) / Double(count - 1))] }
        }
        func views(_ command: String, _ names: [String]) -> PlayPlan { PlayPlan(command: command, inputs: names.map { ["view": .string($0)] }, pace: 0.9) }
        switch kind {
        case "material": return PlayPlan(command: "material.preview", inputs: [["map": "albedo"], ["map": "normal"]], pace: 0.08, isLit: true)
        case "ntex": return PlayPlan(command: "texture.preview", inputs: [["channel": "albedo"], ["channel": "normal"]], pace: 0.08, isLit: true)
        case "motion": return PlayPlan(command: "motion.preview", inputs: steps("time") { .number($0) }, pace: 0.1)
        case "face":
            guard let length = facts["duration"]?.doubleValue, length > 0 else { return nil }
            return PlayPlan(command: "face.preview", inputs: steps("time") { .number($0 * min(length, 600)) }, pace: max(0.08, min(length, 2.4) / Double(count)))
        case "skin", "skintraining": return PlayPlan(command: "skin.preview", inputs: steps("bend") { .number($0 * 120) }, pace: 0.08, swings: true)
        case "cloth":
            guard case .array(let motions)? = facts["motions"], let frames = motions.first?["frames"]?.intValue, frames > 1 else { return nil }
            return PlayPlan(command: "cloth.preview", inputs: steps("frame") { .int(Int(($0 * Double(frames - 1)).rounded())) }, pace: 0.1)
        case "terrain": return views("terrain.preview", ["shaded", "surface", "rivers", "wetness", "strata"])
        case "voxel": return views("voxel.preview", ["shaded", "normals", "chunks", "depth"])
        default: return nil
        }
    }
}

/// Keeps the pictures of the cards that moved last.
@MainActor final class PlayShelf {
    static let maxPixel = 384, keep = 16
    private var made: [String: (sha256: String, play: CardPlay?)] = [:]
    private var order: [String] = []

    /// Runs the tool's preview command for each picture. It writes nothing to the log, because nobody asked for a command.
    func play(_ asset: Asset, facts: JSONValue, registry: CommandRegistry, context: CommandContext) async -> CardPlay? {
        if let known = made[asset.id], known.sha256 == asset.sha256 { used(asset.id); return known.play }
        guard let plan = PlayPlan.plan(kind: asset.kind, facts: facts),
              let field = registry.command(plan.command)?.input.fields.first(where: { $0.position == 0 })?.name else { return nil }
        guard let root = context.project?.root else { return nil }
        var pictures: [CGImage] = []
        for input in plan.inputs {
            var input = input
            input[field] = .string(asset.id)
            input["maxPixel"] = .int(Self.maxPixel)
            let answer = await registry.run(plan.command, input: .object(input), context: context)
            // The pointer went on. What is there so far would not be the whole movement.
            guard !Task.isCancelled else { return nil }
            guard answer.ok, let path = answer.outputs.first?.path else { continue }
            if let picture = await Self.read(root.appending(path: path)) { pictures.append(picture) }
        }
        if plan.isLit { pictures = pictures.count == 2 ? await Self.lit(pictures[0], pictures[1]) : [] }
        let play = pictures.count > 1 ? CardPlay(frames: pictures, pace: plan.pace, swings: plan.swings) : nil
        made[asset.id] = (asset.sha256, play)
        used(asset.id)
        return play
    }

    private func used(_ id: String) {
        order.removeAll { $0 == id }
        order.append(id)
        while order.count > Self.keep { made[order.removeFirst()] = nil }
    }

    @concurrent private nonisolated static func read(_ url: URL) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    /// The color map with a light that goes round once, low enough to show the relief.
    @concurrent nonisolated static func lit(_ color: CGImage, _ normals: CGImage, steps: Int = 24) async -> [CGImage] {
        let side = min(color.width, color.height, normals.width, normals.height, 256)
        guard side > 0, let base = pixels(color, side), let relief = pixels(normals, side) else { return [] }
        // From light to a byte's brightness, as a screen shows it.
        let gain = (0...256).map { Float(pow(Double($0) / 256 * 1.5, 1 / 2.2)) }
        return (0..<steps).compactMap { step in
            guard !Task.isCancelled else { return nil }
            let angle = Float(step) / Float(steps) * 2 * .pi, x = cos(angle) * 0.72, y = sin(angle) * 0.72, z: Float = 0.69
            var out = base
            for i in stride(from: 0, to: out.count, by: 4) {
                let n = SIMD3(Float(relief[i]), Float(relief[i + 1]), Float(relief[i + 2])) / 127.5 - 1
                let light = 0.12 + 0.88 * max(0, (n * SIMD3(x, y, z)).sum())
                let g = gain[min(256, max(0, Int(light * 256)))]
                for c in 0..<3 { out[i + c] = UInt8(min(255, Float(base[i + c]) * g)) }
            }
            return picture(out, side)
        }
    }

    private nonisolated static func pixels(_ image: CGImage, _ side: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = bytes.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return drawn ? bytes : nil
    }
    private nonisolated static func picture(_ bytes: [UInt8], _ side: Int) -> CGImage? {
        guard let data = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
