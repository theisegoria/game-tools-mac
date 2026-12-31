import FaceAnimationStudioKit
import Foundation
import GTCore

/// The credit that CC BY 4.0 asks for, in the words of the tool's THIRD_PARTY_NOTICES.md with its links written out.
/// A test compares it with that file.
enum S11Credit {
    static let part = "S-11 sample head"
    static let sentences = [
        "S-11, a fictional adult head by FaceNinja (https://faceninja.net/), under CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/).",
        "The source release (https://huggingface.co/datasets/faceninjahq/sample-heads/tree/4b3804cf57f69fdeacd3a73899f26d7bddda4155/heads/S-11) was repacked with sparse position deltas, a smaller skin normal map, no morph normal deltas, grayscale shading inside the mouth and a two-joint head and shoulder binding.",
    ]
    static let text = sentences.joined(separator: " ")
    /// CC BY 4.0 also asks to name further changes.
    static let animated = PartLicense(part: part, license: text + " \(Studio.name) added a face animation.")
    /// The tool asks to keep this file beside the head.
    static let noticeName = "S11-LICENSE.txt"
}

/// What the face motion is shown on. Only the mask is the tool's own shape; the others are glTF heads with 52 morph targets.
struct FaceHead {
    static let names = ["mask", "s11", "sorrel"]
    private static let files = ["s11": "S11.glb", "sorrel": "Sorrel.gltf"]

    let name: String
    let rig: FaceRig
    /// What the head's own file says about its owner.
    let licenses: [PartLicense]
    /// True for S-11 and for anything made from it.
    let needsCredit: Bool
    /// The tool's editor fits S-11's lips and eyelids from the start, so that they close. Its command line only does it when asked.
    var fit: S11Fit { rig.supportsS11Contact ? .fitted : .source }

    /// One of the tool's heads, or nil for the mask.
    static func named(_ name: String) throws -> FaceHead? {
        guard let file = files[name] else { return nil }
        return try FaceHead(name: name, data: Data(contentsOf: resource(file)))
    }

    /// A person's own head.
    init(_ url: URL) throws {
        guard ["gltf", "glb"].contains(url.pathExtension.lowercased()) else {
            throw CommandError("usage.wrongFile", "\(url.lastPathComponent) is not a glTF head.", next: "Give a .glb or .gltf file with the 52 named morph targets.")
        }
        // The tool's limit, checked before the file is read.
        guard (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap({ $0 }) ?? 0 <= 64 << 20 else {
            throw CommandError("usage.badHead", "\(url.lastPathComponent) is larger than 64 MB.", next: "Give a smaller head.")
        }
        try self.init(name: url.lastPathComponent, data: Data(contentsOf: url))
    }

    private init(name: String, data: Data) throws {
        self.name = name
        do { rig = try FaceRig(data: data) } catch {
            throw CommandError("usage.badHead", "\(name) cannot be used: \(error.localizedDescription)", next: "Give a self-contained .glb or .gltf with the 52 named morph targets.")
        }
        let copyright = Self.copyright(data)
        needsCredit = rig.supportsS11Contact || copyright?.contains("faceninja.net") == true
        licenses = needsCredit ? [S11Credit.animated] : [PartLicense(part: name, license: copyright ?? "unknown")]
    }

    /// glTF's own field for it, `asset.copyright`.
    private static func copyright(_ data: Data) -> String? {
        struct Scene: Decodable { struct Asset: Decodable { let copyright: String? }; let asset: Asset }
        var json = data
        if data.starts(with: Data("glTF".utf8)), data.count > 20 {
            let length = data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self))) }
            json = data.dropFirst(20).prefix(length)
        }
        return (try? JSONDecoder().decode(Scene.self, from: json))?.asset.copyright
    }

    static func notice() throws -> URL { try resource(S11Credit.noticeName) }

    private final class Anchor {}
    /// FaceResources.bundle is inside the app, or beside the command or the tests.
    private static func resource(_ name: String) throws -> URL {
        let own = Foundation.Bundle(for: Anchor.self), program = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        let places = [Bundle.main.resourceURL, own.resourceURL, own.bundleURL.deletingLastPathComponent(), program, program?.appending(path: "../Resources").standardizedFileURL]
        for place in places.compactMap(\.self) {
            let file = place.appending(path: "FaceResources.bundle/Contents/Resources/\(name)")
            if FileManager.default.fileExists(atPath: file.path) { return file }
        }
        throw CommandError("face.headMissing", "\(name) was not found.", next: "Install Game Tools again, or pass --rig with your own head.")
    }
}
