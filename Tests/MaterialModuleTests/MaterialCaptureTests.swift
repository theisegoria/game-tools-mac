import CryptoKit
import Foundation
import GTCore
import MaterialLabKit
import Testing
@testable import MaterialModule

@Suite struct MaterialCaptureTests {
    /// What Material Capture sends: a square picture, its settings and the phone's own maps.
    private func envelope(_ b: Bench, label: String = "Old wall") async throws -> [String: Any] {
        let picture = try b.picture(), size = 128
        let material = try await MaterialEngine.derive(source: MaterialSource(id: "test", url: picture, semanticLabel: "Phone", category: "Stone", origin: .imported, reviewStatus: "", originalEnvelopeURL: nil),
                                                       recipe: MaterialEngine.defaultRecipe(for: .flat), size: size)
        let bundle = try MaterialBundle.export(material, into: b.folder)
        func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        var maps: [String: Any] = [:]
        for name in ["albedo", "height", "normal", "roughness", "ao", "cavity", "convexity", "slope", "edge"] {
            let bytes = try Data(contentsOf: bundle.appending(path: "\(name).png"))
            maps[name] = ["mime": "image/png", "base64": bytes.base64EncodedString(), "sha256": digest(bytes), "width": size, "height": size,
                          "pixelFormat": name == "height" ? "r16_unorm_png" : name == "albedo" ? "rgba8_srgb_png" : "rgba8_linear_png"] as [String: Any]
        }
        let source = try Data(contentsOf: picture)
        return ["schemaVersion": 1, "bundleKind": "pbr-capture", "runtimeAdmitted": false, "captureId": UUID().uuidString, "semanticLabel": label, "category": "Stone",
                "algorithmVersion": "1.0.0", "recipe": ["preset": "flat", "heightPolarity": 1, "tileWrap": true, "bentNormal": false, "heightStrength": 0.3,
                                                        "roughnessBase": 0.7, "roughnessVariation": 0.2, "aoRadiusPixels": 4] as [String: Any],
                "capture": ["capturedAt": "2026-12-11T00:00:00Z", "orientation": "up", "colorProfile": "sRGB", "captureMode": "file",
                            "crop": ["topLeft": ["x": 0, "y": 0], "topRight": ["x": 1, "y": 0], "bottomLeft": ["x": 0, "y": 1], "bottomRight": ["x": 1, "y": 1]]] as [String: Any],
                "derived": maps, "seamMetrics": ["albedoValueDelta": 0, "heightValueDelta": 0, "heightGradientDelta": 0],
                "sourceMime": "image/png", "sourceBase64": source.base64EncodedString(), "sourceSHA256": digest(source)]
    }

    @Test func aMaterialCaptureBecomesAMaterial() async throws {
        let b = try await Bench(), folder = try CaptureFolder()
        var content = try await envelope(b)
        let url = folder.url.appending(path: "Wall.pbrcapture"), damaged = folder.url.appending(path: "Damaged.pbrcapture")
        try JSONSerialization.data(withJSONObject: content).write(to: url)
        content["sourceSHA256"] = String(repeating: "0", count: 64)
        try JSONSerialization.data(withJSONObject: content).write(to: damaged)
        let made = try await checkCapture(url, damaged: damaged, by: MaterialModule.self, kind: "material", asset: "material")
        #expect(made.settings["label"] == "Old wall" && made.settings["category"] == "Stone" && made.settings["size"] == 128)
        // The settings from the phone.
        let recipe = try MaterialFacts(bundle: made.stored).manifest["recipe"]
        #expect(abs((recipe?["roughness_base"]?.doubleValue ?? 0) - 0.7) < 1e-5 && abs((recipe?["height_strength"]?.doubleValue ?? 0) - 0.3) < 1e-5)
        await b.project.close()
    }
}
