#if DEBUG
import GTCore
import SwiftUI

extension ShellModel {
    /// Sample content for previews only.
    static func sample(open: Bool = true) -> ShellModel {
        let m = ShellModel()
        m.projectName = "Courtyard"
        m.tools = [.init(id: "material", name: "Material Lab", symbol: "circle.lefthalf.filled", accent: 0xC26A3D),
                   .init(id: "texture", name: "Neural Texture", symbol: "square.grid.3x3.fill", accent: 0x2F7BD9),
                   .init(id: "haptic", name: "Haptic Composer", symbol: "waveform", accent: 0x8B5CF6),
                   .init(id: "terrain", name: "Terrain Studio", symbol: "mountain.2", accent: 0x6A8F3A)]
        let brick = picture(0), slate = picture(1), moss = picture(2)
        m.assets = [
            .init(id: "a", name: "Brick", kind: "material", tool: "material",
                  facts: [.init("Size", "2048 × 2048"), .init("Maps", "8"), .init("Preset", "Stone")], origin: .init(command: "material.import"), picture: brick),
            .init(id: "b", name: "Slate", kind: "material", tool: "material", facts: [.init("Size", "1024 × 1024")], picture: slate),
            .init(id: "c", name: "Moss", kind: "material", tool: "material", facts: [.init("Size", "2048 × 2048")], picture: moss),
            .init(id: "d", name: "Brick", kind: "ntex", tool: "texture", state: .outOfDate,
                  facts: [.init("Size on disk", "1.9 MB"), .init("Source size", "22.4 MB"), .init("Quality", "38.2 dB"), .init("Channels", "9")],
                  sources: ["a"], origin: .init(command: "texture.train", summary: "Train a neural texture from a material", settings: [.init("Quality", "Balanced")]), picture: brick),
            .init(id: "e", name: "Contacts", kind: "haptic", tool: "haptic", facts: [.init("Rules", "12"), .init("Length", "4.0 s")]),
        ]
        func job(_ id: Int, _ name: String, _ state: JobState, _ progress: Double, _ message: String, _ caller: Caller) -> JobStatus {
            JobStatus(id: id, request: .init(command: "texture.train", input: [:], lane: .gpu, caller: caller, sources: [], timeLimit: 600,
                                             diskEstimate: 42_000_000, resultName: name, resultKind: "ntex", tool: "texture"),
                      state: state, progress: progress, message: message, log: "")
        }
        m.jobs = [job(7, "Slate", .waitingForApproval, 0, "", .agent), job(6, "Moss", .running, 0.62, "Step 1,240 of 2,000, 36.8 dB", .hand),
                  job(5, "Brick", .done, 1, "", .hand)]
        m.events = [.init(id: 3, time: "14:32", text: "Asked to train Slate", command: "texture.train", caller: .agent),
                    .init(id: 2, time: "14:31", text: "Changed Brick", command: "material.derive", caller: .agent),
                    .init(id: 1, time: "14:20", text: "Imported Brick", command: "material.import", caller: .hand)]
        m.commands = [("material.import", "Make a material from a picture"), ("material.derive", "Change a material's recipe"),
                      ("texture.train", "Train a neural texture from a material"), ("texture.report", "Compare a texture with its material"),
                      ("haptic.render", "Render contacts to a file"), ("terrain.create", "Make a landscape")]
        m.undoName = "Change Brick"
        if open { m.tabs = ["a", "d", "e"]; m.active = "d" }
        return m
    }

    private static func picture(_ kind: Int) -> CGImage? {
        let base: [Color] = [Color(hex: 0xA6563A), Color(hex: 0x59636E), Color(hex: 0x5F7A3A)]
        let view = Canvas { g, size in
            g.fill(Path(CGRect(origin: .zero, size: size)), with: .color(kind == 0 ? Color(hex: 0xB9AFA3) : base[kind].mix(with: .black, by: 0.3)))
            var seed: UInt64 = 7 &+ UInt64(kind)
            func r() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 40) / 16_777_216 }
            if kind == 0 {
                for row in 0..<12 { for col in -1..<6 {
                    let x = Double(col) * 72 + (row % 2 == 0 ? 0 : 36), y = Double(row) * 32
                    g.fill(Path(roundedRect: CGRect(x: x + 2, y: y + 2, width: 67, height: 27), cornerRadius: 3),
                           with: .color(base[0].mix(with: r() > 0.5 ? .black : .orange, by: r() * 0.28)))
                } }
            } else {
                for _ in 0..<900 {
                    let s = kind == 1 ? 10 + r() * 60 : 3 + r() * 16
                    g.fill(Path(ellipseIn: CGRect(x: r() * 400 - 20, y: r() * 400 - 20, width: s, height: kind == 1 ? s * 0.22 : s)),
                           with: .color(base[kind].mix(with: r() > 0.5 ? .black : .white, by: r() * 0.3).opacity(0.6)))
                }
            }
        }.frame(width: 384, height: 384)
        return ImageRenderer(content: view).cgImage
    }
}

#Preview("Asset open", traits: .fixedLayout(width: 1280, height: 800)) { ShellWindow(model: .sample()) }
#Preview("All assets", traits: .fixedLayout(width: 1280, height: 800)) { ShellWindow(model: .sample(open: false)) }
#Preview("Dark", traits: .fixedLayout(width: 1280, height: 800)) { ShellWindow(model: .sample(open: false)).preferredColorScheme(.dark) }
#Preview("Commands", traits: .fixedLayout(width: 1280, height: 800)) {
    let m = ShellModel.sample(); m.showCommands = true
    return ShellWindow(model: m)
}
#endif
