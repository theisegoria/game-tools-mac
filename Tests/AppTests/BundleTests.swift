import Foundation
import Testing
@testable import GTApp

/// Looks inside the built app: the notices of every tool whose code it holds, no model weights, and its icon.
struct BundleTests {
    private struct Lock: Decodable { struct Tool: Decodable { let id, folder: String; let linked: Bool }; let tools: [Tool] }

    @Test func showsEveryToolsNotices() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let lock = try JSONDecoder().decode(Lock.self, from: Data(contentsOf: root.appending(path: "tools.lock.json")))
        let shown = Notice.all(in: builtApp.appending(path: "Contents/Resources"))
        var found = 0
        for tool in lock.tools where tool.linked {
            let folder = root.deletingLastPathComponent().appending(path: tool.folder)
            for name in ["NOTICE", "THIRD_PARTY_NOTICES.md"] {
                guard let text = try? String(contentsOf: folder.appending(path: name), encoding: .utf8) else { continue }
                found += 1
                let same = shown[tool.id]?.first { $0.name == name }?.text == text.trimmingCharacters(in: .whitespacesAndNewlines)
                #expect(same, "The app doesn't show \(tool.folder)/\(name). Add it to script/notices.xcfilelist.")
            }
        }
        #expect(found > 0 && Set(shown.keys).isSubset(of: lock.tools.filter(\.linked).map(\.id)))
    }

    @Test func hasItsIcon() throws {
        let app = try #require(Bundle(url: builtApp)), name = try #require(app.object(forInfoDictionaryKey: "CFBundleIconName") as? String, "the app has no icon")
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/xcrun")
        process.arguments = ["assetutil", "--info", builtApp.appending(path: "Contents/Resources/Assets.car").path]
        process.standardOutput = pipe
        try process.run()
        let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        struct Entry: Decodable { let AssetType, Name, Appearance: String? }
        let looks = try JSONDecoder().decode([Entry].self, from: data).filter { $0.AssetType == "IconImageStack" && $0.Name == name }.compactMap(\.Appearance)
        // The system makes the clear version from the tinted one.
        #expect(Set(looks) == ["NSAppearanceNameAqua", "NSAppearanceNameDarkAqua", "ISAppearanceTintable"])
    }

    /// Those weights are for non-commercial use only. A person brings their own copy.
    @Test func holdsNoModelWeights() throws {
        let names = try FileManager.default.subpathsOfDirectory(atPath: builtApp.path).map { $0.lowercased() }
        #expect(names.count > 10)
        #expect(names.filter { $0.contains("moge") || $0.contains("dinov2") || $0.contains(".mlmodelc") || $0.contains(".mlpackage") || $0.contains(".safetensors") } == [])
    }
}
