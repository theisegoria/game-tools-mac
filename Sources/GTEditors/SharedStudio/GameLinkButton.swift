import StudioKit
import SwiftUI

// Stands in for the tool's file of the same name, which is left out. The tool sends on its own, without a question before a new terrain
// and without a line in the project's log. Here the button does what the app's Send to Game does, and nothing is sent by saving.

/// The tool's document holds one of these.
@MainActor final class GameLinkSession {
    weak var requests: EditorRequests?
    nonisolated init() {}
    /// The tool's own document writer calls this. Saving never sends.
    func saved(_ project: Project) {}
}

struct GameLinkButton: View {
    let document: StudioDocument

    var body: some View {
        let requests = document.gameLink.requests
        Button("Send to Game", systemImage: "paperplane") { requests?.onSend?() }
            .help(Text(verbatim: requests?.sendHelp?() ?? ""))
            .disabled(requests?.onSend == nil)
    }
}
