import Foundation
import NeuralClothKit
import SwiftUI

// The tool's app files compile into this module. A name declared here wins over an imported one, so these stand-ins reach the
// tool's views without changing its source. HapticEditor/ToolBridge.swift does the same for the studios whose kit is StudioKit.

extension EnvironmentValues {
    /// SwiftUI's own value is read-only and belongs to the window. Here it belongs to the open project.
    @Entry var undoManager: UndoManager?
    @Entry var editorStorage: EditorStorage?
    @Entry var openWindow = ToolWindows()
}

/// View settings of one open editor. They last as long as its host.
@MainActor @Observable final class EditorStorage {
    var values: [String: any Sendable] = [:]
}

/// SwiftUI's version would write the tool's settings into the app's own.
@MainActor @propertyWrapper struct AppStorage<Value: Sendable>: @MainActor DynamicProperty {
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

    var projectedValue: Binding<Value> { Binding(get: { wrappedValue }, set: { wrappedValue = $0 }) }
}

/// The tool opens its training queue in a window of its own, which the app doesn't have.
struct ToolWindows: Sendable {
    var asked: @MainActor @Sendable () -> Void = {}
    @MainActor func callAsFunction(id: String) { asked() }
}

/// The tool's trainer. A value of this type can't exist, so nothing in this editor can train.
/// Training is `cloth.train`, a job that waits for approval.
struct NeuralClothTrainer {
    private let none: Never
    var checkpointError: (any Error)? { nil }
    init(project: ClothProject) throws { throw ClothProjectError.invalid("Game Tools trains with cloth.train.") }
    func train(reportInterval: Int, progress: (TrainingProgress) -> Void, shouldContinue: () -> Bool, checkpointURL: URL?,
               checkpointInterval: Int, resumeFrom: URL?) throws -> NeuralClothModel { switch none {} }
}

extension StudioModel {
    /// Always false: the queue would train inside the app. The build puts this check into the tool's `enqueue`. See targets/cloth.yml.
    func mayTrainHere() -> Bool {
        ClothEditorHost.askToTrain(self)
        return false
    }
}

/// The build adds these constants when it changes the tool's files, so this doesn't compile when that step is skipped.
let changedToolFiles = [trainingQueueIsChanged, workspaceIsChanged, garmentCheckSheetIsChanged, playbackControlsAreChanged, clothViewportIsChanged]
