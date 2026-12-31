import AppKit
import Foundation
import GTCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// A small picture of what is in a project, for the welcome window. It lies in .gametools, which is never shared,
/// and is made again from the assets' own pictures.
enum ProjectCover {
    static let path = ".gametools/cover.png"
    static let width = 288, height = 192

    /// Up to four pictures beside each other: one fills the cover, two share it, four sit in the corners.
    static func draw(_ pictures: [CGImage]) -> CGImage? {
        let shown = Array(pictures.prefix(pictures.count >= 4 ? 4 : min(pictures.count, 2)))
        guard !shown.isEmpty, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        let columns = shown.count == 1 ? 1 : 2, rows = shown.count == 4 ? 2 : 1, gap = 4.0
        let w = (Double(width) - gap * Double(columns - 1)) / Double(columns), h = (Double(height) - gap * Double(rows - 1)) / Double(rows)
        for (i, picture) in shown.enumerated() {
            let cell = CGRect(x: Double(i % columns) * (w + gap), y: Double(rows - 1 - i / columns) * (h + gap), width: w, height: h)
            // The middle of the picture fills its cell.
            let scale = max(w / Double(picture.width), h / Double(picture.height)), size = CGSize(width: Double(picture.width) * scale, height: Double(picture.height) * scale)
            context.saveGState()
            context.clip(to: cell)
            context.draw(picture, in: CGRect(x: cell.midX - size.width / 2, y: cell.midY - size.height / 2, width: size.width, height: size.height))
            context.restoreGState()
        }
        return context.makeImage()
    }

    /// Only a convenience, so a failure stays quiet. Nothing is written through a link that came with the project.
    @concurrent static func save(_ pictures: [CGImage], in root: URL) async {
        let folder = root.appending(path: ".gametools", directoryHint: .isDirectory)
        guard let kind = try? FileManager.default.attributesOfItem(atPath: folder.path(percentEncoded: false).trimmingSuffix("/"))[.type] as? FileAttributeType,
              kind == .typeDirectory, let cover = draw(pictures) else { return }
        let data = NSMutableData()
        guard let png = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(png, cover, nil)
        guard CGImageDestinationFinalize(png) else { return }
        try? (data as Data).write(to: root.appending(path: path), options: .atomic)
    }

    struct Glance: Sendable { var cover: CGImage?; var assets: Int?; var isThere = true }

    /// What the welcome window says about a project that isn't open. The files may be anything, so little of them is read.
    @concurrent static func glance(at root: URL) async -> Glance {
        struct Listed: Decodable { struct Item: Decodable {}; let assets: [Item] }
        let file = root.appending(path: "project.json"), files = FileManager.default
        guard files.fileExists(atPath: file.path(percentEncoded: false)) else { return Glance(isThere: false) }
        var glance = Glance()
        func isSmall(_ url: URL, _ limit: Int) -> Bool { ((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize).map { $0 <= limit } ?? false }
        if isSmall(file, 20 << 20), let data = try? Data(contentsOf: file) { glance.assets = (try? JSONDecoder().decode(Listed.self, from: data))?.assets.count }
        let picture = root.appending(path: path)
        if isSmall(picture, 4 << 20), let source = CGImageSourceCreateWithURL(picture as CFURL, nil) {
            glance.cover = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: width,
                                                                          kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        return glance
    }
}

private extension String {
    /// `lstat` follows a link when the path ends with a slash.
    func trimmingSuffix(_ end: String) -> String { hasSuffix(end) ? String(dropLast(end.count)) : self }
}

/// One recent project: its cover, its name, how much is in it and where it is.
struct RecentRow: View {
    let url: URL
    let open: () -> Void
    @State private var glance: ProjectCover.Glance?
    @State private var hovering = false
    var body: some View {
        let isGone = glance?.isThere == false
        Button(action: open) {
            HStack(spacing: 14) {
                Group {
                    if let cover = glance?.cover { Image(decorative: cover, scale: 2).resizable().aspectRatio(contentMode: .fill) } else {
                        Rectangle().fill(.quaternary).overlay { Image(systemName: isGone ? "questionmark.folder" : "shippingbox").font(.title2).foregroundStyle(.secondary) }
                    }
                }
                .frame(width: 96, height: 64).clipShape(.rect(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: url.lastPathComponent).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    if isGone { Text("Not found").font(.callout).foregroundStyle(Color.attention) } else if let count = glance?.assets { Text("\(count) assets").font(.callout).foregroundStyle(.secondary) }
                    Text(verbatim: (url.deletingLastPathComponent().path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
                Spacer(minLength: 0)
            }
            .padding(8).contentShape(.rect)
            .background(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(url.path(percentEncoded: false))
        .accessibilityHint("Opens the project")
        .task(id: url) { glance = await ProjectCover.glance(at: url) }
    }
}
