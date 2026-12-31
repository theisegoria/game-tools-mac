import CoreGraphics
import Foundation
import ImageIO

/// Turns the answer of a preview command, such as `asset.preview`, into an MCP image: PNG, at most 1024 pixels on the long side.
enum PreviewImage {
    static let maxPixel = 1024
    static let maxBytes = 1024 * 1024
    /// A picture file larger than this is not opened.
    static let maxSource = 64 * 1024 * 1024

    /// The command gives the picture as base64 in `result.png`, or as a PNG file in its outputs or `result.path`.
    static func result(_ answer: CommandAnswer, project: URL?) -> JSONValue {
        var answer = answer
        var source: Data?
        if case .object(var o) = answer.result, let text = o["png"]?.stringValue {
            source = text.utf8.count <= maxSource ? Data(base64Encoded: text) : nil
            o["png"] = nil      // the picture travels once, as an image
            answer.result = .object(o)
        } else if let path = answer.outputs.map(\.path).first(where: isPNG) ?? answer.result["path"]?.stringValue.flatMap({ isPNG($0) ? $0 : nil }),
                  let url = MCPServer.url(path, project),
                  let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxSource {
            source = try? Data(contentsOf: url)
        }
        guard let source else {
            answer.warnings.append("There is no picture for this asset.")
            return MCPServer.result(answer)
        }
        guard let image = small(source) else {
            answer.warnings.append("The picture could not be read or is too large to send.")
            return MCPServer.result(answer)
        }
        return MCPServer.result(answer, image: image)
    }

    private static func isPNG(_ path: String) -> Bool { path.lowercased().hasSuffix(".png") }

    /// Smaller and smaller until it fits.
    static func small(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        for size in [maxPixel, 768, 512, 256] {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: size]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let png = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            if png.length <= maxBytes { return png as Data }
        }
        return nil
    }
}
