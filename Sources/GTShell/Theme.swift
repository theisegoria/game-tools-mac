import SwiftUI

/// Neutral chrome everywhere. Colour belongs to a tool, and only the active tool's colour is on screen at full strength.
public struct ToolStyle: Hashable, Sendable {
    public let id, name, symbol: String
    public let accent: UInt32
    let fillHex, light, dark: UInt32
    public init(id: String, name: String, symbol: String, accent: UInt32) {
        self.id = id; self.name = name; self.symbol = symbol; self.accent = accent
        fillHex = Contrast.of(accent, 4, on: 0xFFFFFF, towards: 0)
        light = Contrast.of(accent, 5, on: 0xFFFFFF, towards: 0)
        dark = Contrast.of(accent, 4.7, on: 0x1E1E1E, towards: 255)
    }
    /// The colour as it was designed, for tinted backgrounds.
    public var color: Color { Color(hex: accent) }
    /// Under a white symbol.
    var fill: Color { Color(hex: fillHex) }
    /// For symbols, text and controls on the window. The same hue, as much darker or lighter as reading needs.
    public var ink: Color { Color(light: light, dark: dark) }
}

/// Contrast as WCAG 2 measures it: text needs 4.5 to 1, symbols 3 to 1.
enum Contrast {
    static func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
    /// `color`, moved towards black (0) or white (255) until it has this contrast.
    static func of(_ color: UInt32, _ wanted: Double, on ground: UInt32, towards end: Double) -> UInt32 {
        for step in 0...50 {
            let part = Double(step) / 50
            let mixed = [16, 8, 0].reduce(UInt32(0)) { sum, shift in
                sum | UInt32((Double(color >> UInt32(shift) & 255) * (1 - part) + end * part).rounded()) << UInt32(shift)
            }
            if ratio(mixed, ground) >= wanted { return mixed }
        }
        return end == 0 ? 0 : 0xFFFFFF
    }
    private static func luminance(_ hex: UInt32) -> Double {
        func part(_ shift: UInt32) -> Double {
            let v = Double(hex >> shift & 255) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * part(16) + 0.7152 * part(8) + 0.0722 * part(0)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

extension Color {
    /// System orange and red are too pale to read on a light window.
    public static let attention = Color(light: 0xB45300, dark: 0xFF9F0A)
    public static let failure = Color(light: 0xC4261D, dark: 0xFF7A70)
    /// Orange under white text.
    static let attentionFill = Color(hex: 0xB45300)

    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { NSColor(Color(hex: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)) })
    }
}

extension View {
    /// An animation for people who don't mind movement. With Reduce Motion the change just happens.
    func moves<V: Equatable>(_ animation: Animation, value: V) -> some View { modifier(Moves(animation: animation, value: value)) }
}

private struct Moves<V: Equatable>: ViewModifier {
    let animation: Animation
    let value: V
    @Environment(\.accessibilityReduceMotion) private var still
    func body(content: Content) -> some View { content.animation(still ? nil : animation, value: value) }
}

enum Metric {
    static let gap: CGFloat = 12
    static let inset: CGFloat = 16
    static let card: CGFloat = 14
    static let tile: CGFloat = 7
}

/// A tool's symbol on its own colour. The same mark appears in the sidebar, tabs, jobs and the command list.
public struct ToolMark: View {
    let style: ToolStyle
    var size: CGFloat
    public init(style: ToolStyle, size: CGFloat = 20) { self.style = style; self.size = size }
    public var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(style.fill.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: style.symbol).font(.system(size: size * 0.52, weight: .semibold)).foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}

/// Takes the room its text needs, up to a limit. In a scroll view, `frame(maxWidth:)` would let a long name run on.
struct AtMost: Layout {
    let width: CGFloat
    init(_ width: CGFloat) { self.width = width }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: min(proposal.width ?? width, width), height: proposal.height)) ?? .zero
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Goes on in a new row where the room ends.
struct Rows: Layout {
    let spacing: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { places(proposal.width ?? .infinity, subviews).size }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, point) in zip(subviews, places(bounds.width, subviews).points) {
            view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }
    private func places(_ width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = [], next = CGPoint.zero, row: CGFloat = 0, widest: CGFloat = 0
        for size in subviews.map({ $0.sizeThatFits(.unspecified) }) {
            if next.x > 0, next.x + size.width > width + 0.5 { next = CGPoint(x: 0, y: next.y + row + spacing); row = 0 }
            points.append(next)
            next.x += size.width; row = max(row, size.height); widest = max(widest, next.x)
        }
        return (points, CGSize(width: widest, height: next.y + row))
    }
}

/// The asset's picture, or its tool's mark when it has none.
struct AssetTile: View {
    let asset: ShellAsset
    let style: ToolStyle
    var size: CGFloat = 32
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        Group {
            if let picture = asset.picture {
                Image(decorative: picture, scale: 2).resizable().aspectRatio(contentMode: .fill)
            } else {
                Rectangle().fill(style.color.opacity(0.16))
                    .overlay { Image(systemName: style.symbol).font(.system(size: size * 0.42, weight: .medium)).foregroundStyle(style.ink) }
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: min(size * 0.22, 12)))
        .overlay { RoundedRectangle(cornerRadius: min(size * 0.22, 12), style: .continuous).strokeBorder(.primary.opacity(contrast == .increased ? 0.6 : 0.1), lineWidth: contrast == .increased ? 1 : 0.5) }
        .accessibilityHidden(true)
    }
}
