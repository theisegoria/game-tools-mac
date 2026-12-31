import CryptoKit
import Foundation
import GTCore
import ImageIO
import UniformTypeIdentifiers

/// What a .pbrmaterial folder says about itself. Reads only.
struct MaterialFacts {
    let bundle: URL
    let manifest: JSONValue

    init(bundle: URL) throws {
        self.bundle = bundle
        let file = bundle.appending(path: "manifest.json")
        guard let data = try? Data(contentsOf: file), let json = try? JSONDecoder().decode(JSONValue.self, from: data),
              json["bundle_kind"]?.stringValue == "pbr-material-bundle", case .object = json["maps"] else {
            throw CommandError("material.unreadable", "\(bundle.lastPathComponent) is not a Material Lab material.",
                               next: "Import a picture with material.import.")
        }
        manifest = json
    }

    var mapNames: [String] {
        guard case .object(let maps) = manifest["maps"] else { return [] }
        return maps.keys.sorted()
    }

    /// The map's file, or nil when it is missing or named outside the folder.
    func file(of map: String) -> URL? {
        guard let name = manifest["maps"]?[map]?["file"]?.stringValue, !name.contains("/"), !name.hasPrefix(".") else { return nil }
        let url = bundle.appending(path: name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var size: Int? { manifest["maps"]?["albedo"]?["width"]?.intValue }
    /// Made with the learned model, whose weights may not be used commercially.
    var usedLearnedModel: Bool {
        guard let weights = manifest["guide_normals"]?["weights_sha256"]?.stringValue else { return false }
        return weights != "unknown"
    }
    /// Maps that did not come from the base colour, so deriving again would lose them.
    var hasAuthoredMaps: Bool {
        manifest["authored_inputs"] != nil || manifest["source"]?["source_kind"]?.stringValue == "derived_bundle"
    }

    var problems: [String] {
        mapNames.compactMap { name in
            guard let url = file(of: name), let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return "\(name): the file is missing" }
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return hash == manifest["maps"]?[name]?["sha256"]?.stringValue ? nil : "\(name): the file changed after it was made"
        }
    }

    var json: JSONValue {
        let maps = mapNames.map { name -> JSONValue in
            let m = manifest["maps"]?[name]
            return .object(["name": .string(name), "width": m?["width"] ?? .null, "height": m?["height"] ?? .null,
                            "format": m?["pixel_format"] ?? .null, "madeFrom": m?["provenance"] ?? .null])
        }
        return .object([
            "label": manifest["semantic_label"] ?? .null,
            "algorithm": manifest["algorithm_version"] ?? .null,
            "size": size.map(JSONValue.int) ?? .null,
            "normals": manifest["normal_convention"] ?? .null,
            "maps": .array(maps),
            "recipe": manifest["recipe"] ?? .null,
            "seams": manifest["seam_metrics"] ?? .null,
            "usedLearnedModel": .bool(usedLearnedModel),
            "problems": .array(problems.map(JSONValue.string)),
        ])
    }

    /// A PNG no larger than `maxPixel`. Never enlarges.
    func preview(map: String, maxPixel: Int) throws -> Data {
        guard let url = file(of: map) else {
            throw CommandError("usage.noSuchMap", "This material has no \(map) map.", next: "It has: \(mapNames.joined(separator: ", ")).")
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixel)]
        let data = NSMutableData()
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let png = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw CommandError("material.unreadable", "The \(map) map cannot be read as a picture.")
        }
        CGImageDestinationAddImage(png, image, nil)
        guard CGImageDestinationFinalize(png) else { throw CommandError("material.previewFailed", "The preview could not be written.") }
        return data as Data
    }
}
