#if DEBUG
import GTCore
import NeuralTextureKit
import SwiftUI

/// Made-up maps and jobs. No training and no files.
@MainActor enum TextureSample {
    static let origin = Origin(command: "texture.train", settings: [:], sources: [AssetSource(asset: "a", sha256: "1", role: "material")])
    static let material = Asset(id: "a", name: "Panels", kind: "material", tool: "material", path: "Assets/Panels.pbrmaterial", sha256: "1", origin: nil)
    static let texture = Asset(id: "d", name: "Panels", kind: "ntex", tool: "texture", path: "Assets/Panels.ntex", sha256: "2", origin: origin)
    static let scan = TextureSession.Scan(trainable: true, size: 2048, roles: [.albedo, .normal, .roughness, .ambientOcclusion, .height, .metallic], problems: [])
    static let quality = TextureSession.Quality(mean: 37.6, channels: [.albedo: 36.9, .normal: 38.4, .roughness: 40.1], sameMaterial: true)
    static let losses = (1...60).map { i in TextureSession.Loss(step: i * 25, value: 0.08 * pow(Double(i), -0.9) * (1 + 0.12 * sin(Double(i) * 1.7))) }

    static func context(_ asset: Asset, _ jobs: [JobStatus] = []) -> EditorContext {
        EditorContext(asset: asset, url: URL(filePath: "/sample"), jobs: jobs) { name, _ in CommandAnswer(command: name, output: CommandOutput()) }
    }
    static func job(_ state: JobState, _ progress: Double = 0, id: Int = 1, step: Int? = nil, asset: String? = nil, error: CommandError? = nil) -> JobStatus {
        let metrics: JSONValue = step.map { ["step": .int($0), "steps": 2400, "loss": .number(0.08 / Double($0)), "secondsLeft": 74] } ?? [:]
        return JobStatus(id: id, request: JobRequest(command: "texture.train", input: [:], lane: .gpu, caller: .hand, sources: origin.sources, timeLimit: 600,
                                                     diskEstimate: 1, resultName: "Panels", resultKind: "ntex", tool: "texture"),
                         state: state, progress: progress, metrics: metrics, asset: asset, error: error, log: "")
    }
    /// The original, and the same a little blurred, as a small file would give.
    static func comparison(size: Int = 256) -> TextureComparison {
        let target = DemoMaterial.target(size: size), n = target.outputs
        var decoded = target.texels
        for y in 0..<size { for x in 0..<size { for c in 0..<n {
            let sides = [(1, 0), (size - 1, 0), (0, 1), (0, size - 1)].reduce(Float(0)) { $0 + target.texels[((y + $1.1) % size * size + (x + $1.0) % size) * n + c] }
            decoded[(y * size + x) * n + c] = 0.4 * target.texels[(y * size + x) * n + c] + 0.15 * sides
        } } }
        return TextureComparison(layout: target.layout, extent: size, decoded: decoded, original: target.texels,
                                 facts: .init(size: 2048, textureBytes: 1_930_000, sourceBytes: 22_400_000, bitsPerTexel: 3.7))
    }

    static func settings() -> TextureSession { TextureSession(context(material), scan: scan) }
    static func running() -> TextureSession { TextureSession(context(material, [job(.running, 0.62, step: 1500)]), scan: scan, losses: losses) }
    static func failed() -> TextureSession {
        TextureSession(context(material, [job(.failed, error: CommandError("texture.trainingFailed", "Training failed: the Mac ran out of memory.", next: "Try a smaller size."))]), scan: scan)
    }
    static func compare(_ view: TextureSession.View = .split) -> TextureSession {
        let session = TextureSession(context(texture), scan: scan, comparison: comparison(), quality: quality)
        session.view = view
        return session
    }
}
private extension View {
    func sample() -> some View { tint(Color(red: 0.29, green: 0.5, blue: 0.84)).background(.background) }
}

#Preview("Compare", traits: .fixedLayout(width: 760, height: 560)) { TextureEditor(session: TextureSample.compare()).sample() }
#Preview("Compare, dark", traits: .fixedLayout(width: 760, height: 560)) { TextureEditor(session: TextureSample.compare()).sample().preferredColorScheme(.dark) }
#Preview("Difference", traits: .fixedLayout(width: 760, height: 560)) { TextureEditor(session: TextureSample.compare(.difference)).sample() }
#Preview("Settings", traits: .fixedLayout(width: 760, height: 560)) { TextureEditor(session: TextureSample.settings()).sample() }
#Preview("Settings, dark", traits: .fixedLayout(width: 760, height: 560)) { TextureEditor(session: TextureSample.settings()).sample().preferredColorScheme(.dark) }
#Preview("Running", traits: .fixedLayout(width: 760, height: 560)) { TextureEditor(session: TextureSample.running()).sample() }
#Preview("Running, dark", traits: .fixedLayout(width: 760, height: 560)) { TextureEditor(session: TextureSample.running()).sample().preferredColorScheme(.dark) }
#Preview("Failed", traits: .fixedLayout(width: 760, height: 560)) { TextureEditor(session: TextureSample.failed()).sample() }
#endif
