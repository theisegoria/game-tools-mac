import CoreGraphics
import Foundation
import GTCore
import ImageIO
import NeuralTextureKit
import Testing
@testable import TextureModule

extension TextureModuleTests {
    private func green(_ url: URL) throws -> [Int] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let data = try #require(image.dataProvider?.data) as Data, step = image.bitsPerPixel / 8
        return (0..<image.height).flatMap { y in (0..<image.width).map { Int(data[y * image.bytesPerRow + $0 * step + 1]) } }
    }

    @Test func projectExport() async throws {
        let bench = try await Bench()
        let material = try await bench.addMaterial(settings: ["license": "CC0-1.0", "commercialUse": "yes"])
        let asset = try await bench.train(Self.short()).asset
        let registry = CommandRegistry(modules: [ProjectModule.self, TextureModule.self])
        func export(_ input: JSONValue) async throws -> CommandAnswer {
            let a = await registry.run("project.export", input: input, context: CommandContext(caller: .cli, project: bench.project, jobs: nil))
            if let e = a.error { throw e }
            return a
        }
        func file(_ path: String) -> URL { bench.project.root.appending(path: "Exports/\(path)") }
        func origin(_ path: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file(path).appending(path: "ntex/\(asset.name)/origin.json"))) }
        let only: JSONValue = .array([.string(asset.id)])

        let one = try await export(["profile": "generic", "assets": only, "name": "One"])
        #expect(one.warnings.isEmpty)
        _ = try await export(["profile": "generic", "assets": only, "name": "Two"])
        #expect(try FileHash.sha256(of: file("generic/One")) == FileHash.sha256(of: file("generic/Two")))
        #expect(try origin("generic/One")["commercialUse"] == "yes" && origin("generic/One")["licenses"] == [["part": "picture", "license": "CC0-1.0"]])
        let place = file("generic/One/ntex/\(asset.name)"), maps = "\(asset.name)-maps-mip0"
        #expect(try FileHash.sha256(of: place.appending(path: bench.project.url(of: asset).lastPathComponent)) == asset.sha256)
        _ = try await bench.ok("texture.decode", ["texture": .string(asset.id)])
        #expect(try FileHash.sha256(of: place.appending(path: maps)) == FileHash.sha256(of: file("decoded/\(maps)")))

        for name in ["generic", "blender"] {
            try await expectSameWithPlusY(name, bench.project, FileManager.default.temporaryDirectory) { input in
                guard case .object(let fields) = input else { return try await export(input) }
                return try await export(.object(fields.merging(["assets": only]) { $1 }))
            }
        }

        // An engine whose green points down gets turned pictures, and a warning for the file that cannot be turned.
        let profile = bench.project.root.appending(path: "Profiles/down.json")
        try FileManager.default.createDirectory(at: profile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"name":"down","upAxis":"z","units":"cm","normalY":"-y","formats":{"ntex":["png","source"]},"layout":"{kind}/{name}"}"#.utf8).write(to: profile)
        let down = try await export(["profile": "down", "assets": only])
        #expect(down.warnings.count == 1 && down.warnings[0].contains("the source export has normalY +y"), "\(down.warnings)")
        #expect(try origin("down/Export")["data"] == ["png": ["normalY": "-y"], "source": ["normalY": "+y"]])
        let normal = "\(maps)/\(asset.name)_normal_mip0.png", turned = file("down/Export/ntex/\(asset.name)")
        let a = try green(place.appending(path: normal)), b = try green(turned.appending(path: normal))
        #expect(a.count == 64 * 64 && zip(a, b).allSatisfy { abs(255 - $0 - $1) <= 1 } && a != b)
        let albedo = "\(maps)/\(asset.name)_albedo_mip0.png"
        #expect(try Data(contentsOf: place.appending(path: albedo)) == Data(contentsOf: turned.appending(path: albedo)))

        // Changed material: exported, marked, and no claim about the terms.
        let other = try await bench.addMaterial("Other", roughnessSize: 32)
        let staged = try await bench.project.stagingFolder().appending(path: "Brick.pbrmaterial")
        try FileManager.default.copyItem(at: bench.project.url(of: other), to: staged)
        _ = try await bench.project.replace(material.id, staged: staged, origin: nil, caller: .hand)
        let late = try await export(["profile": "generic", "assets": only, "name": "Late"])
        #expect(late.warnings.contains { $0.contains("out of date") })
        #expect(try origin("generic/Late")["state"] == "outOfDate" && origin("generic/Late")["commercialUse"] == "unknown")
    }

    /// What was known when the training was asked for stays with the texture, whatever happens to the material.
    @Test func aKnownNoSurvivesTheMaterial() async throws {
        let bench = try await Bench()
        let paid = try await bench.addMaterial("Paid", settings: ["license": "Shop terms", "commercialUse": "no"])
        // Its picture may be sold, but it was made with Material Lab's learned model.
        let learned = try await bench.addMaterial("Learned", settings: ["license": "CC0-1.0", "commercialUse": "yes"], manifest: ["guide_normals": ["weights_sha256": "abc"]])
        // Made again without the model since, but its colour still comes from it.
        let cleaned = try await bench.addMaterial("Cleaned", settings: ["license": "CC0-1.0", "commercialUse": "yes", "baseColorUsedLearnedModel": true])
        let picture: JSONValue = ["part": "picture", "license": "CC0-1.0"], model: JSONValue = ["part": "learned normals", "license": "CC-BY-NC-SA-4.0"]
        for (material, licenses) in [(paid, [["part": "picture", "license": "Shop terms"]]), (learned, [picture, model]), (cleaned, [picture, model])] {
            let texture = try await bench.train(Self.short(["material": .string(material.id)])).asset
            func origin() async throws -> JSONValue? { try await bench.ok("texture.decode", ["texture": .string(texture.id)], dryRun: true).result["origin"] }
            let before = try await origin()
            #expect(before?["commercialUse"] == "no" && before?["licenses"] == .array(licenses), "\(material.name)")
            try await bench.project.remove(material.id, caller: .hand)
            let after = try await origin()
            #expect(after?["commercialUse"] == "no" && after?["licenses"] == .array(licenses), "\(material.name) removed")
            #expect(after?["sources"]?.arrayValue?.last?["kind"] == "material")
        }
    }

    @Test func aBrokenFileIsNotPassedOn() async throws {
        let bench = try await Bench()
        let staged = try await bench.project.stagingFolder().appending(path: "Bad.ntex")
        try Data("not a texture".utf8).write(to: staged)
        _ = try await bench.project.add(staged: staged, name: "Bad", kind: "ntex", tool: "texture", origin: nil, caller: .hand)
        let a = await CommandRegistry(modules: [ProjectModule.self, TextureModule.self])
            .run("project.export", input: ["profile": "generic"], context: CommandContext(caller: .cli, project: bench.project, jobs: nil))
        #expect(a.error?.code == "texture.unreadable" && bench.files("Exports").isEmpty && bench.files(".gametools/staging").isEmpty)
    }

    /// The plan's own example: Brick.pbrmaterial beside Brick.ntex.
    @Test func aTextureMayHaveTheNameOfItsMaterial() async throws {
        let bench = try await Bench()
        let material = try await bench.addMaterial()
        let (texture, _) = try await bench.train(["material": "Brick", "length": "preview", "steps": 1])
        #expect(texture.name == "Brick" && texture.kind == "ntex")
        _ = try await bench.ok("texture.scan", ["material": "Brick"])
        _ = try await bench.ok("texture.inspect", ["texture": "Brick"])
        #expect(try await bench.ok("texture.report", ["texture": "Brick", "material": "Brick"]).error == nil)
        #expect(await bench.answer("texture.train", ["material": "Brick", "length": "preview", "steps": 1]).error?.code == "asset.exists")
        // One export of the whole project holds both, each in its own folder.
        try FileManager.default.createDirectory(at: bench.project.root.appending(path: "Profiles"), withIntermediateDirectories: true)
        try Data(#"{"name":"both","upAxis":"y","units":"m","normalY":"+y","formats":{"material":["source"],"ntex":["source"]},"layout":"{kind}/{name}"}"#.utf8)
            .write(to: bench.project.root.appending(path: "Profiles/both.json"))
        let all = CommandRegistry(modules: [ProjectModule.self, TextureModule.self])
        func run(_ name: String, _ input: JSONValue) async -> CommandAnswer {
            await all.run(name, input: input, context: CommandContext(caller: .cli, project: bench.project, jobs: nil))
        }
        #expect(await run("project.export", ["profile": "both"]).error == nil)
        #expect(bench.files("Exports/both/Export").filter { $0.hasSuffix("origin.json") } == ["material/Brick/origin.json", "ntex/Brick/origin.json"])
        // A command that takes every kind has to ask. The answer lists the ids with their kinds.
        let asked = await run("asset.inspect", ["asset": "Brick"]).error
        #expect(asked?.code == "asset.ambiguous" && asked?.message.contains("material \(material.id)") == true && asked?.message.contains("ntex \(texture.id)") == true)
    }
}
