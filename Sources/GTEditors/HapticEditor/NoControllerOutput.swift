import StudioKit
import SwiftUI

/// Takes the place of the tool's TriggerTrialSheet.swift, which this target leaves out because it drives a real controller.
struct TriggerTrialSheet: View {
    let document: StudioDocument
    let action: PressAction
    let materials: [SurfacePreset]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Trigger tests aren't available here", systemImage: "gamecontroller").font(.title3.bold())
            Text("Game Tools doesn't drive controllers yet. Open this file in Haptic Composer to run a trigger test.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(20).frame(width: 380)
    }
}

/// Copied from the left-out file: the review of saved trials shows this text.
extension TriggerTrial.End {
    var displayedReason: LocalizedStringKey {
        switch self {
        case .stopped: "Test stopped"
        case .timeout: "Test finished"
        case .inactive: "Stopped when the window became inactive"
        case .disconnected: "Controller disconnected"
        case .interrupted: "Stopped after a gap in input sampling"
        case .invalidInput: "Stopped after invalid controller input"
        case .settingsChanged: "Stopped because the press settings changed"
        case .queueFull: "Stopped because input changes may have been lost"
        case .staleInput: "Stopped because trigger input was delayed"
        case .ownershipLost: "Controller input is no longer available"
        }
    }
}
