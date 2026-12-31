import AppKit
import GTCore
import GTShell

/// One asset of one open project: the value of its own window.
public struct AssetPlace: Codable, Hashable, Sendable {
    public let project: URL
    public let asset: String
}

/// A window of the project: its main one, or the one of a single asset.
public enum WindowPlace: Hashable { case project, asset(String) }

/// What the session needs to know of a window. Tests have one without a screen.
@MainActor protocol WindowPeer: AnyObject {
    /// Not minimized, not hidden behind the app's other windows, and on the space the person looks at.
    var isSeen: Bool { get }
    /// Brings it where the person can see it.
    func comeForward()
}

/// An asset in a window of its own is in no tab. `model.apart` lists them, and each window closes itself once its asset is not in there.
extension ProjectSession {
    /// The asset the person works on: the one in the window in front.
    public var frontID: String? {
        if case .asset(let id) = frontPlace, model.apart.contains(id) { id } else { model.active }
    }
    func place(of id: String) -> WindowPlace { model.apart.contains(id) ? .asset(id) : .project }

    /// Moving makes the asset's view anew, and coming back changes the tab in front. A sheet on either window would go with its view,
    /// and what was typed in it as well. A question or a form would stay behind.
    func mayMove(_ id: String) -> Bool { !isLeaving && !covers(place(of: id)) && !covers(.project) }

    /// The asset's window has closed: by its button, or because the asset is not in it any more.
    public func windowClosed(of id: String) {
        let choice = closeChoices.removeValue(forKey: id)
        peers[.asset(id)] = nil
        guard model.apart.contains(id), !isLeaving else { return }
        switch choice {
        case .save:
            // When that fails, the window comes back with the edits, and the reason is shown there.
            Task { if await save(id) { model.leaveWindow(id) } else { model.showApart(id) } }
        case .discard:
            discard(id)
            model.leaveWindow(id)
        // Closed without an answer. Nothing is thrown away, so a tab takes the edits.
        case nil where unsaved.contains(id):
            model.leaveWindow(id)
            if !model.tabs.contains(id) { model.tabs.append(id) }
        case nil: model.leaveWindow(id)
        }
    }

    // MARK: Where a question goes

    /// One about an asset goes to the asset's window, which comes forward for it. Any other goes to the project's window, or to one
    /// that the person can see.
    func choosePlace(for question: Question) -> WindowPlace {
        if let id = question.about, model.apart.contains(id) { return .asset(id) }
        let isSeen = { (place: WindowPlace) in self.peers[place]?.isSeen ?? (place == .project) }
        return ([.project, frontPlace] + model.apart.map(WindowPlace.asset)).first(where: isSeen) ?? .project
    }
}

/// A window on the screen.
@MainActor final class ScreenWindow: WindowPeer {
    weak var window: NSWindow?
    init(_ window: NSWindow) { self.window = window }
    var isSeen: Bool {
        guard let window, window.isVisible, !window.isMiniaturized, window.isOnActiveSpace else { return false }
        // Behind another app all windows are hidden, and that says nothing.
        return !NSApp.isActive || window.occlusionState.contains(.visible)
    }
    func comeForward() {
        guard let window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        // In another app, the person decides when to come back. The Dock says that something waits.
        if NSApp.isActive { window.makeKeyAndOrderFront(nil) } else { window.orderFront(nil); NSApp.requestUserAttention(.informationalRequest) }
    }
}
