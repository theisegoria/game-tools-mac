import SwiftUI

/// Says that another program is training, before a job on the GPU starts. It looks again while it is on screen.
public struct TrainingNote: View {
    let look: () async -> String?
    @State private var text: String?
    public init(_ look: @escaping () async -> String?) { self.look = look }
    public var body: some View {
        Group {
            if let text { Label(text, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true) }
        }
        .task {
            while !Task.isCancelled {
                text = await look()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}
