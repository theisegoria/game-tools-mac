import CoreGraphics
import Foundation
import GTCore
import ImageIO
@testable import MaterialModule
import Testing
import UniformTypeIdentifiers

/// A temporary folder with an open project, removed at the end.
final class Bench: Sendable {
    let folder: URL
    let project: ProjectStore
    let registry = CommandRegistry(modules: [MaterialModule.self])

    init() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "gt-material-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        project = try await ProjectStore.create(at: folder.appending(path: "Game", directoryHint: .isDirectory))
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    func answer(_ name: String, _ input: JSONValue, dryRun: Bool = false) async -> CommandAnswer {
        await registry.run(name, input: input, context: CommandContext(caller: .cli, project: project, jobs: nil, dryRun: dryRun))
    }
    func ok(_ name: String, _ input: JSONValue, dryRun: Bool = false) async throws -> CommandAnswer {
        let a = await answer(name, input, dryRun: dryRun)
        if let e = a.error { throw e }
        return a
    }
    func only() async throws -> Asset { try #require(await project.assets().first) }
    func files(_ path: String) -> [String] { (try? FileManager.default.subpathsOfDirectory(atPath: project.root.appending(path: path).path))?.sorted() ?? [] }

    /// A brick-like picture with some noise.
    func picture(_ name: String = "wall.png", width: Int = 128, height: Int = 128) throws -> URL {
        var bytes = [UInt8](repeating: 255, count: width * height * 4), state: UInt32 = 7
        for y in 0..<height { for x in 0..<width {
            state = state &* 1_664_525 &+ 1_013_904_223
            let mortar = y % 16 < 2 || (x + (y / 16 % 2) * 16) % 32 < 2
            let noise = Int(state >> 27), i = (y * width + x) * 4
            bytes[i] = UInt8(mortar ? 180 + noise : 140 + noise); bytes[i + 1] = UInt8(mortar ? 175 + noise : 60 + noise); bytes[i + 2] = UInt8(mortar ? 165 + noise : 45 + noise)
        } }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let url = folder.appending(path: name)
        let out = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(out, image, nil)
        try #require(CGImageDestinationFinalize(out))
        return url
    }
}

func pixelSize(_ url: URL) -> Int? {
    guard let s = CGImageSourceCreateWithURL(url as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return nil }
    return max(i.width, i.height)
}
