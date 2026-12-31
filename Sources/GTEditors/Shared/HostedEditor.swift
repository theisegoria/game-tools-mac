import SwiftUI

// This folder is compiled into every hosted editor. The editors can't share a module, because each one replaces names of its own tool.

/// What a studio's editor asks the app to do. The studio's own buttons end here, so the app's rules apply to them too.
@MainActor public final class EditorRequests {
    public init() {}

    var onSend: (() -> Void)?
    var sendHelp: (() -> String)?
    var onExport: (([String: String]) -> Void)?
    var onHistoryCut: (() -> Void)?
    /// The finished product that the studio shows, such as the light bake that fits the open project.
    var product: (() -> URL?)?
    /// The studio's view settings.
    weak var storage: EditorStorage?

    /// The editor that was last in front, in its tab and among the windows. A save panel knows no document, so it asks this one.
    static weak var front: EditorRequests?

    func close() {
        (onSend, sendHelp, onExport, onHistoryCut, product) = (nil, nil, nil, nil, nil)
        if Self.front === self { Self.front = nil }
    }
}

/// Every host.
@MainActor public protocol HostedEditor: AnyObject {
    var requests: EditorRequests { get }
}
extension HostedEditor {
    /// The person pressed the studio's Send to Game.
    public var onSend: (() -> Void)? { get { requests.onSend } set { requests.onSend = newValue } }
    /// What that button sends, for its help.
    public var sendHelp: (() -> String)? { get { requests.sendHelp } set { requests.sendHelp = newValue } }
    /// The person exports for a game. The values are fields of the tool's export command, as far as the studio knows them,
    /// and `product`, the path of the finished product that the studio shows.
    public var onExport: (([String: String]) -> Void)? { get { requests.onExport } set { requests.onExport = newValue } }
    /// The history stored in the file is full, and an edit made it drop its oldest steps. Called once.
    public var onHistoryCut: (() -> Void)? { get { requests.onHistoryCut } set { requests.onHistoryCut = newValue } }
}

extension View {
    /// `isFront`: the editor's tab and its window are both in front.
    func hosted(by requests: EditorRequests, isFront: Bool) -> some View {
        onChange(of: isFront, initial: true) { if isFront { EditorRequests.front = requests } }
    }
}

/// The window belongs to the project: its name is the title and the asset's name the subtitle. The tools call these to put their own there,
/// and the inner title would win.
extension View {
    func navigationTitle(_ title: String) -> some View { self }
    func navigationSubtitle(_ subtitle: String) -> some View { self }
}
