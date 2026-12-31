import AppKit
import MetalKit
import SwiftUI
import Testing

/// A window that is never shown.
@MainActor final class Offscreen {
    let window: NSWindow
    init(_ view: AnyView) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: 1100, height: 700))
    }
    func settle(_ seconds: Double = 0.8) async {
        window.contentView?.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .seconds(seconds))
        window.contentView?.layoutSubtreeIfNeeded()
    }
    func picture() throws -> NSBitmapImageRep {
        let view = try #require(window.contentView)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }
    func colors() throws -> Int {
        let picture = try picture()
        var colors = Set<String>()
        for x in stride(from: 0, to: picture.pixelsWide, by: 7) {
            for y in stride(from: 0, to: picture.pixelsHigh, by: 7) { if let c = picture.colorAt(x: x, y: y) { colors.insert("\(c)") } }
        }
        return colors.count
    }
    /// The Metal view the editor made, which shows that its shaders loaded and its mesh arrived.
    var metalView: MTKView? {
        func find(_ view: NSView?) -> MTKView? { view.flatMap { v in v as? MTKView ?? v.subviews.lazy.compactMap { find($0) }.first } }
        return find(window.contentView)
    }
}

func save(_ picture: NSBitmapImageRep, _ name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["GT_PICTURE_DIR"] else { return }
    try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
}
