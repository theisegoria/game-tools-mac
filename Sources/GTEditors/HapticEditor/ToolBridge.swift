import SwiftUI
import StudioKit

// The tool's App files compile into this module. A name declared here wins over SwiftUI's,
// so these stand-ins reach the tool's views without changing its source.

// The tool declares this in StudioApp.swift, which we leave out.
extension Color {
    static let studio = Theme.color(Studio.accent)
}

extension EnvironmentValues {
    /// SwiftUI's own value is read-only and belongs to the window. Here it belongs to the open file.
    @Entry var undoManager: UndoManager?
    @Entry var editorStorage: EditorStorage?
}

/// View settings of one open editor, such as its workspace. They last as long as its host.
@MainActor @Observable final class EditorStorage {
    var values: [String: any Sendable] = [:]
}

/// SwiftUI's version only works in a SwiftUI scene, and would share one value between all editors in a window.
@MainActor @propertyWrapper struct SceneStorage<Value: Sendable>: @MainActor DynamicProperty {
    private let key: String
    private let initial: Value
    @Environment(\.editorStorage) private var storage
    @State private var local: Value

    init(wrappedValue: Value, _ key: String) {
        self.key = key
        initial = wrappedValue
        _local = State(initialValue: wrappedValue)
    }

    var wrappedValue: Value {
        get {
            guard let storage else { return local }
            return storage.values[key] as? Value ?? initial
        }
        nonmutating set {
            if let storage { storage.values[key] = newValue } else { local = newValue }
        }
    }

    var projectedValue: Binding<Value> {
        Binding(get: { wrappedValue }, set: { wrappedValue = $0 })
    }
}

/// The tool's own sidebar beside its content. SwiftUI's version can't be used inside the app window's split view:
/// macOS counts the outer sidebar's width a second time, which leaves an empty strip and squeezes the content.
struct NavigationSplitView<Sidebar: View, Detail: View>: View {
    private let sidebar: Sidebar
    private let detail: Detail

    init(@ViewBuilder sidebar: () -> Sidebar, @ViewBuilder detail: () -> Detail) {
        self.sidebar = sidebar()
        self.detail = detail()
    }

    var body: some View {
        HStack(spacing: 0) {
            // The tool's navigationSplitViewColumnWidth does nothing out here, so the width is set once for all tools.
            sidebar.listStyle(.sidebar).frame(width: 190)
            Divider()
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
