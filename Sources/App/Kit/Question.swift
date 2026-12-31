import SwiftUI

/// Something the window must ask or tell. Tests answer it by calling a choice's action.
@MainActor public struct Question: Identifiable {
    public struct Choice: Identifiable {
        public enum Kind { case normal, destructive, cancel }
        public let id: String
        public let title: String
        public let kind: Kind
        /// Return presses it. The system chooses when no choice says so.
        public let isDefault: Bool
        let action: () -> Void
        init(_ id: String, _ title: String, _ kind: Kind = .normal, isDefault: Bool = false, action: @escaping () -> Void = {}) {
            self.id = id; self.title = title; self.kind = kind; self.isDefault = isDefault; self.action = action
        }
        var role: ButtonRole? { switch kind { case .normal: nil; case .destructive: .destructive; case .cancel: .cancel } }
    }
    public let id = UUID()
    public let title: String
    public let message: String
    /// The asset it is about. It is asked over that asset's own window, if it has one.
    public var about: String?
    public let choices: [Choice]

    static func ok(_ action: @escaping () -> Void = {}) -> Choice { Choice("ok", String(localized: "OK"), .cancel, action: action) }
    static func cancel(isDefault: Bool = false, _ action: @escaping () -> Void = {}) -> Choice {
        Choice("cancel", String(localized: "Cancel"), .cancel, isDefault: isDefault, action: action)
    }
}
