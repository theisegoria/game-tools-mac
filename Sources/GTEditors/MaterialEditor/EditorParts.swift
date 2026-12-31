import GTCore
import SwiftUI

enum EditorMetric {
    static let gap: CGFloat = 12
    static let inset: CGFloat = 16
}

/// One line of news above an editor's content. Errors can be closed.
struct EditorNotice: View {
    enum Tone { case info, warning, error }
    let tone: Tone
    let text: Text
    var detail: String?
    var close: (() -> Void)?

    init(_ tone: Tone, _ text: Text, detail: String? = nil, close: (() -> Void)? = nil) {
        self.tone = tone; self.text = text; self.detail = detail; self.close = close
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                text.font(.callout)
                if let detail { Text(verbatim: detail).font(.caption).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let close {
                Button(action: close) { Label("Dismiss", systemImage: "xmark").labelStyle(.iconOnly).frame(width: 22, height: 22).contentShape(.rect) }
                    .buttonStyle(.borderless).help("Dismiss")
            }
        }
        .padding(.horizontal, EditorMetric.inset).padding(.vertical, 8)
        .background(tone == .info ? AnyShapeStyle(.quinary) : AnyShapeStyle(color.opacity(0.12)))
        .accessibilityElement(children: .contain)
    }
    private var symbol: String {
        switch tone { case .info: "info.circle"; case .warning: "exclamationmark.triangle"; case .error: "exclamationmark.octagon" }
    }
    private var color: Color { switch tone { case .info: .secondary; case .warning: .orange; case .error: .red } }
}

/// Lets a picture repeat across a square, or fill it once.
struct MapPicture: View {
    let image: CGImage
    var repeats = 1
    var body: some View {
        GeometryReader { box in
            let side = box.size.width / CGFloat(repeats)
            VStack(spacing: 0) {
                ForEach(0..<repeats, id: \.self) { _ in
                    HStack(spacing: 0) {
                        ForEach(0..<repeats, id: \.self) { _ in
                            Image(decorative: image, scale: 1).resizable().interpolation(.high).frame(width: side, height: side)
                        }
                    }
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
    }
}
