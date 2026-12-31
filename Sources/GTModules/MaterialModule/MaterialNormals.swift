import Foundation
import GTCore
import ImageIO
import MaterialLabCore

public extension MaterialModule {
    /// Whether a format of material.export fixes the direction of green by itself. It then takes no `green`.
    static func fixesGreen(_ format: String) -> Bool { MaterialNormals.direction(format).isFixed }
}

/// Material Lab writes every format with the normals that its engine expects. A game with its own shaders may want the other direction,
/// so the exported picture is turned. The material itself stays as it is.
enum MaterialNormals {
    /// Which way green points in a format's normal map. Fixed ones are part of a standard, and whoever reads the format knows it.
    static func direction(_ format: String) -> (green: EngineProfile.NormalY, isFixed: Bool) {
        switch format {
        case "glb", "usdz", "materialx": (.plus, true)
        case "minecraft-labpbr": (.minus, true)
        case "unreal": (.minus, false)
        default: (.plus, false)
        }
    }

    /// A person's choice wins, but most people who choose a format for an engine want what the engine expects.
    static func engineWarning(_ name: String, _ format: String, _ green: EngineProfile.NormalY?) -> String? {
        let usual = direction(format)
        guard let green, !usual.isFixed, green != usual.green else { return nil }
        return "\(name): the normals in the \(format) export are \(green.rawValue), as asked for. This format's engine normally expects \(usual.green.rawValue)."
    }

    /// Turns the normal map of an export that was just written into `folder`.
    static func turn(in folder: URL) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter {
            let name = $0.lowercased()
            return name.hasSuffix("normal.png") || name.hasSuffix("normalmap.png")
        }
        guard names.count == 1, let name = names.first else {
            throw CommandError("material.exportFailed", "This export has \(names.count) normal maps, so green cannot be turned.", next: "Leave --green out.")
        }
        try turn(picture: folder.appending(path: name))

        // Material Lab's note beside the pictures names the direction too.
        let note = folder.appending(path: "material-lab-export.json")
        guard var facts = try JSONSerialization.jsonObject(with: Data(contentsOf: note)) as? [String: Any], var files = facts["files"] as? [String: String],
              let role = files[name] else { return }
        files[name] = role.contains("OpenGL") ? role.replacing("OpenGL", with: "DirectX") : role.replacing("DirectX", with: "OpenGL")
        facts["files"] = files
        try JSONSerialization.data(withJSONObject: facts, options: [.prettyPrinted, .sortedKeys]).write(to: note)
    }

    /// Changes nothing but green, and writes with Material Lab's own encoder.
    static func turn(picture file: URL) throws {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.bitsPerComponent == 8, let data = image.dataProvider?.data as Data? else {
            throw CommandError("material.exportFailed", "\(file.lastPathComponent) cannot be read back.")
        }
        let width = image.width, height = image.height, step = image.bitsPerPixel / 8, rowBytes = image.bytesPerRow
        guard step >= 3 else { throw CommandError("material.exportFailed", "\(file.lastPathComponent) cannot be read back.") }
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        data.withUnsafeBytes { from in
            for y in 0..<height {
                for x in 0..<width {
                    let i = y * rowBytes + x * step, o = (y * width + x) * 4
                    rgba[o] = from[i]; rgba[o + 1] = 255 - from[i + 1]; rgba[o + 2] = from[i + 2]
                    if step > 3 { rgba[o + 3] = from[i + 3] }
                }
            }
        }
        var bytes: UnsafePointer<UInt8>?, length = 0, message = [CChar](repeating: 0, count: 512)
        let png = rgba.withUnsafeBufferPointer { pixels in
            var map = PBRLabMap(pixels: pixels.baseAddress, width: UInt32(width), height: UInt32(height), row_bytes: width * 4, byte_count: pixels.count,
                                format: PBRLabPixelFormatRGBA8Linear)
            return PBRLabEncodeMapPNG(&map, &bytes, &length, &message, message.count)
        }
        defer { PBRLabFreePNG(png) }
        guard png != nil, let bytes else {
            let why = String(decoding: message.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            throw CommandError("material.exportFailed", "\(file.lastPathComponent) cannot be written: \(why)")
        }
        try Data(bytes: bytes, count: length).write(to: file)
    }
}
