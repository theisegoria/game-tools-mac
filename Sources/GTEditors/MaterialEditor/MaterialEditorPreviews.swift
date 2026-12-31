#if DEBUG
import CoreGraphics
import GTCore
import ImageIO
import MaterialLabKit
import SwiftUI
import UniformTypeIdentifiers

/// Small made-up bricks, in a temporary folder.
enum MaterialSample {
    static func picture(in folder: URL, size: Int = 256) throws -> URL {
        var bytes = [UInt8](repeating: 255, count: size * size * 4), state: UInt32 = 7
        for y in 0..<size { for x in 0..<size {
            state = state &* 1_664_525 &+ 1_013_904_223
            let row = y / 32, column = (x + row % 2 * 32) / 64
            let mortar = y % 32 < 3 || (x + row % 2 * 32) % 64 < 3
            let tone = (row * 37 + column % 4 * 61) % 40, noise = Int(state >> 28), i = (y * size + x) * 4
            let colour = mortar ? (176, 168, 156) : (138 + tone, 66 + tone / 2, 48 + tone / 3)
            bytes[i] = UInt8(colour.0 + noise); bytes[i + 1] = UInt8(colour.1 + noise); bytes[i + 2] = UInt8(colour.2 + noise)
        } }
        let url = folder.appending(path: "bricks.png")
        guard let provider = CGDataProvider(data: Data(bytes) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent),
              let out = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(out, image, nil)
        guard CGImageDestinationFinalize(out) else { throw CocoaError(.fileWriteUnknown) }
        return url
    }

    /// Runs the engine here and now. Only for previews and tests.
    static func bundle(in folder: URL, size: Int = 256) throws -> (url: URL, material: DerivedMaterial) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let recipe = LibraryPreset.all.first.map(MaterialRecipe.library) ?? MaterialEngine.defaultRecipe(for: .stone)
        let material = try MaterialEngine.derive(source: MaterialSource(imageURL: picture(in: folder, size: size), label: "Brick"), recipe: recipe, size: size,
                                                 control: DerivationControl { _ in })
        return (try MaterialBundle.export(material, into: folder), material)
    }

    static func asset(_ hash: String = "1") -> Asset {
        Asset(id: "a", name: "Brick", kind: "material", tool: "material", path: "Assets/Brick.pbrmaterial", sha256: hash, origin: nil)
    }
}

@MainActor private func sampleSession(_ mode: MaterialSession.Mode = .solid) -> MaterialSession? {
    let folder = FileManager.default.temporaryDirectory.appending(path: "gt-material-preview-\(UUID().uuidString)")
    guard let made = try? MaterialSample.bundle(in: folder), let file = try? MaterialFile(made.url) else { return nil }
    let context = EditorContext(asset: MaterialSample.asset(), url: made.url) { name, _ in CommandAnswer(command: name, output: CommandOutput()) }
    let session = MaterialSession(context, file: file, preview: made.material)
    session.mode = mode
    if mode == .flat { session.map = .normal }
    return session
}
private struct Sample<Content: View>: View {
    let session: MaterialSession?
    @ViewBuilder let content: (MaterialSession) -> Content
    var body: some View {
        if let session { content(session).tint(Color(red: 0.78, green: 0.45, blue: 0.23)).background(.background) } else { Text(verbatim: "No sample") }
    }
}

#Preview("3D", traits: .fixedLayout(width: 760, height: 560)) { Sample(session: sampleSession()) { MaterialEditor(session: $0) } }
#Preview("3D, dark", traits: .fixedLayout(width: 760, height: 560)) { Sample(session: sampleSession()) { MaterialEditor(session: $0) }.preferredColorScheme(.dark) }
#Preview("Map", traits: .fixedLayout(width: 760, height: 560)) { Sample(session: sampleSession(.flat)) { MaterialEditor(session: $0) } }
#Preview("Map, dark", traits: .fixedLayout(width: 760, height: 560)) { Sample(session: sampleSession(.flat)) { MaterialEditor(session: $0) }.preferredColorScheme(.dark) }
#Preview("Settings", traits: .fixedLayout(width: 280, height: 720)) { Sample(session: sampleSession()) { MaterialRecipePanel(session: $0) } }
#Preview("Settings, dark", traits: .fixedLayout(width: 280, height: 720)) { Sample(session: sampleSession()) { MaterialRecipePanel(session: $0) }.preferredColorScheme(.dark) }
#endif
