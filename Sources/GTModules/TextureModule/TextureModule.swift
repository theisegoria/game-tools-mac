import CryptoKit
import Foundation
import GTCore
import NeuralTextureKit

/// Neural Texture: trains a small network that replaces a material's stack of maps. Stores single .ntex files only.
public enum TextureModule: ToolModule {
    /// The library has no version of its own to read, so this must match tools.lock.json. A test checks it.
    static let version = "1.2.0"

    public static let descriptor = ModuleDescriptor(
        id: "texture", name: "Neural Texture", symbol: "square.grid.3x3.square", accent: 0x4A7FD6, toolVersion: version)

    public static let assetKinds = [
        AssetKind(id: kindID, fileExtension: NTEXFormat.fileExtension, isFolder: false,
                  inspect: { facts(try model(at: $0)) },
                  preview: { url, side in
                      let model = try model(at: url)
                      return try preview(model, role: model.layout.roles.contains(.albedo) ? .albedo : model.layout.roles[0], maxPixel: side)
                  }),
    ]
    public static let commands = [scan, train, decode, report, inspect, preview]
    public static let jobRunners = [JobRunner(command: "texture.train", run: runTraining)]

    static let kindID = "ntex"
    static let toolID = "texture"
    static let materialKind = "material"

    static func model(at url: URL) throws -> NeuralTextureModel {
        do { return try NTEXFormat.read(url) } catch {
            throw CommandError("texture.unreadable", "\(url.lastPathComponent) cannot be read: \(error.localizedDescription)", next: "Train it again.")
        }
    }

    static func facts(_ model: NeuralTextureModel) -> JSONValue {
        .object([
            "name": .string(model.name), "size": .int(model.size), "mips": .int(model.mips),
            "channels": .array(model.layout.roles.map { .string($0.rawValue) }),
            "density": model.density.map { .string($0.rawValue) } ?? .null, "hiddenWidth": .int(model.hiddenWidth),
            "payloadBytes": .int(model.payloadBytes), "bitsPerTexel": .number(model.bitsPerTexel),
        ])
    }

    /// One channel as a PNG, from the largest mip that fits.
    static func preview(_ model: NeuralTextureModel, role: ChannelRole, maxPixel: Int) throws -> Data {
        guard model.layout.entry(for: role) != nil else {
            throw CommandError("usage.noSuchChannel", "This texture has no \(role.rawValue) channel.",
                               next: "It has: \(model.layout.roles.map(\.rawValue).joined(separator: ", ")).")
        }
        let mip = (0..<model.mips).first { model.size >> $0 <= maxPixel } ?? model.mips - 1
        let file = FileManager.default.temporaryDirectory.appending(path: "gametools-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        try writePNG(model, role: role, mip: mip, decoded: model.decodeMip(mip), to: file, heightBits: 8)
        return try Data(contentsOf: file)
    }

    /// Same bit depth and channel count as `neural-texture decode`.
    static func writePNG(_ model: NeuralTextureModel, role: ChannelRole, mip: Int, decoded: [Float], to file: URL, heightBits: Int = 16, flipGreen: Bool = false) throws {
        var rgba = model.decodedRGBA(mip: mip, role: role, decoded: decoded)
        if flipGreen { for i in stride(from: 1, to: rgba.count, by: 4) { rgba[i] = 1 - rgba[i] } }
        try TextureImage.writePNG(rgba: rgba, width: model.size >> mip, height: model.size >> mip,
                                  to: file, bitDepth: role == .height ? heightBits : 8, channels: role.components == 1 ? 1 : 3)
    }
}
