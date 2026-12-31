import AppKit
import Foundation
import SwiftUI
import Testing

/// How a picture is taken. Sizes are in points.
struct Look {
    var width: CGFloat = 1280, height: CGFloat = 800
    var dark = false, contrast = false, japanese = false

    static let small = Look(width: 980, height: 620)

    fileprivate var appearance: NSAppearance? {
        let name: NSAppearance.Name = contrast ? (dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua) : dark ? .darkAqua : .aqua
        return NSAppearance(named: name)
    }
}

/// The test process has no text of its own. This gives it the app's Japanese, read from the same catalogs in the same order.
/// `String(localized:)` doesn't ask here, so a few names, such as those of a texture's maps, stay English in the pictures.
final class JapaneseText: Bundle, @unchecked Sendable {
    static let table: [String: String] = {
        let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../..").standardizedFileURL.path
        let list = (try? String(contentsOfFile: root + "/script/app_text.xcfilelist", encoding: .utf8)) ?? ""
        return list.split(separator: "\n").filter { $0.hasSuffix(".xcstrings") }.reduce(into: [:]) { all, line in
            all.merge(read(URL(filePath: String(line).replacing("$(SRCROOT)", with: root)))) { first, _ in first }
        }
    }()
    private static func read(_ url: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: url), let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let strings = root["strings"] as? [String: [String: Any]] else { return [:] }
        return strings.compactMapValues { entry in
            let ja = (entry["localizations"] as? [String: Any])?["ja"] as? [String: Any]
            let plural = ((ja?["variations"] as? [String: Any])?["plural"] as? [String: Any])?["other"] as? [String: Any]
            return ((plural ?? ja)?["stringUnit"] as? [String: Any])?["value"] as? String
        }
    }
    override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        Self.table[key] ?? super.localizedString(forKey: key, value: value, table: tableName)
    }
    /// SwiftUI's own lookup.
    @objc(localizedAttributedStringForKey:value:table:localization:)
    func attributed(_ key: String, _ value: String?, _ table: String?, _ localization: String?) -> NSAttributedString {
        NSAttributedString(string: localizedString(forKey: key, value: value, table: table))
    }
    @MainActor static func use(_ on: Bool) { object_setClass(Bundle.main, on ? JapaneseText.self : Bundle.self) }
}

/// Scroll bars that are always there, as with a mouse. For this process only.
@MainActor let mouseScrollBars: Bool = {
    var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    arguments["AppleShowScrollBars"] = "Always"
    UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    return NSScroller.preferredScrollerStyle == .legacy
}()

/// Draws a view in a window that is never shown. Set EDITOR_SHOTS to a folder to keep the picture.
@MainActor @discardableResult func picture(_ name: String, _ view: some View, _ look: Look = Look()) async throws -> NSBitmapImageRep {
    _ = mouseScrollBars
    JapaneseText.use(look.japanese)
    defer { JapaneseText.use(false) }
    let size = CGSize(width: look.width, height: look.height)
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.appearance = look.appearance
    let host = NSHostingView(rootView: view.environment(\.locale, Locale(identifier: look.japanese ? "ja" : "en")))
    host.sceneBridgingOptions = [.toolbars, .title]
    window.contentView = host
    defer { window.contentView = nil }
    window.setContentSize(size)
    for _ in 0..<2 {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(400))
    }
    #expect(!window.isVisible)
    let whole = host.superview ?? host
    let bitmap = try #require(whole.bitmapImageRepForCachingDisplay(in: whole.bounds))
    look.appearance?.performAsCurrentDrawingAppearance { whole.cacheDisplay(in: whole.bounds, to: bitmap) }
    if let folder = ProcessInfo.processInfo.environment["EDITOR_SHOTS"] {
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "\(name).png"))
    }
    return bitmap
}

/// The size a view takes when it is offered this much room. More than offered means that something is cut off.
@MainActor func size(of view: some View, width: CGFloat, height: CGFloat = 600, japanese: Bool = false) -> CGSize {
    _ = mouseScrollBars
    JapaneseText.use(japanese)
    defer { JapaneseText.use(false) }
    return NSHostingController(rootView: view.environment(\.locale, Locale(identifier: japanese ? "ja" : "en"))).sizeThatFits(in: CGSize(width: width, height: height))
}
