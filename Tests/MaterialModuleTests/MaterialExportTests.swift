import Foundation
import GTCore
import ImageIO
import MaterialLabKit
@testable import MaterialModule
import Testing

@Suite struct MaterialExportTests {
    private static func bench(_ settings: [String: JSONValue] = [:]) async throws -> (Bench, CommandRegistry) {
        let bench = try await Bench()
        let input: [String: JSONValue] = ["picture": .string(try bench.picture().path), "name": "Brick", "preset": "rusted-steel", "license": "CC0-1.0", "commercialUse": "yes"]
        _ = try await bench.ok("material.import", .object(input.merging(settings) { $1 }))
        return (bench, CommandRegistry(modules: [ProjectModule.self, MaterialModule.self]))
    }
    private func export(_ b: Bench, _ r: CommandRegistry, _ input: JSONValue) async -> CommandAnswer {
        await r.run("project.export", input: input, context: CommandContext(caller: .cli, project: b.project, jobs: nil))
    }

    @Test(arguments: ["generic", "blender"]) func shippedProfiles(_ profile: String) async throws {
        let (bench, registry) = try await Self.bench()
        let one = await export(bench, registry, ["profile": .string(profile), "name": "One"])
        #expect(one.ok && one.warnings.isEmpty && one.result["profile"]?["from"] == "shipped", "\(String(describing: one.error)) \(one.warnings)")
        #expect(await export(bench, registry, ["profile": .string(profile), "name": "Two"]).ok)
        let root = bench.project.root.appending(path: "Exports/\(profile)")
        #expect(try FileHash.sha256(of: root.appending(path: "One")) == FileHash.sha256(of: root.appending(path: "Two")))

        // The same files as the tool's own command.
        let place = root.appending(path: "One/material/Brick")
        for (format, name) in [("glb", "Brick.glb"), profile == "blender" ? ("blender", "Brick-blender") : ("materialx", "Brick-materialx")] {
            _ = try await bench.ok("material.export", ["material": "Brick", "format": .string(format)])
            #expect(try FileHash.sha256(of: place.appending(path: name)) == FileHash.sha256(of: bench.project.root.appending(path: "Exports/\(format)/\(name)")))
        }
        let note = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: place.appending(path: "origin.json")))
        #expect(note["commercialUse"] == "yes" && note["licenses"] == [["part": "picture", "license": "CC0-1.0"]] && note["tool"]?["version"] == "1.7.0")
        #expect(note["sources"]?.arrayValue?.first?["sha256"]?.stringValue == (try await bench.only().sha256))
        #expect(!String(decoding: try note.data(), as: UTF8.self).contains(bench.folder.path))
    }

    private func pixels(_ url: URL) throws -> (width: Int, rgba: [[Int]]) {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let data = try #require(image.dataProvider?.data) as Data, step = image.bitsPerPixel / 8
        return (image.width, (0..<step).map { c in (0..<image.height).flatMap { y in (0..<image.width).map { Int(data[y * image.bytesPerRow + $0 * step + c]) } } })
    }

    /// A profile asks for one direction of green and gets it in every format that leaves it open. The material itself stays as it is.
    @Test func everyFormatHasTheNormalsTheProfileAsksFor() async throws {
        let (bench, registry) = try await Self.bench(["directx": true])
        let ids = ["source"] + ExportTarget.all.map(\.id)
        #expect(MaterialModule.exporters[0].formats == ids)
        func profile(_ name: String, _ normal: String) throws {
            let url = bench.project.root.appending(path: "Profiles/\(name).json")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let json: JSONValue = ["name": .string(name), "upAxis": "y", "units": "m", "normalY": .string(normal), "layout": "{name}", "formats": ["material": .array(ids.map(JSONValue.string))]]
            try json.data().write(to: url)
        }
        try profile("up", "+y"); try profile("down", "-y")
        let up = await export(bench, registry, ["profile": "up"]), down = await export(bench, registry, ["profile": "down"])
        #expect(up.ok && down.ok, "\(String(describing: up.error)) \(String(describing: down.error))")
        // This material keeps the picture's own direction, so only its unchanged copy can be the wrong way round.
        let kept = try MaterialFacts(bundle: bench.project.url(of: try await bench.only())).manifest["normal_convention"]?.stringValue?.lowercased()
        func others(_ a: CommandAnswer) -> [String] { a.warnings.filter { !$0.contains("engine normally expects") } }
        #expect(others(up).count == (kept == "-y" ? 1 : 0) && others(down).count == (kept == "-y" ? 0 : 1), "\(up.warnings) \(down.warnings)")
        #expect((others(up) + others(down)).allSatisfy { $0.contains("the source export has normalY") })
        // A chosen direction wins, also against the engine, and says so.
        #expect(up.warnings.filter { $0.contains("engine normally expects") } == ["Brick: the normals in the unreal export are +y, as asked for. This format's engine normally expects -y."])
        #expect(down.warnings.count - others(down).count == 6)
        #expect(up.result["assets"]?.arrayValue?.first?["data"]?["unreal"] == ["normalY": "+y"])

        func place(_ name: String) -> URL { bench.project.root.appending(path: "Exports/\(name)/Export/Brick") }
        let open = ["unreal", "unity", "unity-hdrp", "godot", "blender", "substance", "roblox"]
        for target in ExportTarget.all {
            let name = MaterialModule.exportName("Brick", target), a = place("up").appending(path: name), b = place("down").appending(path: name)
            guard open.contains(target.id) else {
                #expect(try FileHash.sha256(of: a) == FileHash.sha256(of: b), "\(target.id)")
                continue
            }
            let files = try FileManager.default.subpathsOfDirectory(atPath: a.path).sorted()
            #expect(files == (try FileManager.default.subpathsOfDirectory(atPath: b.path).sorted()))
            let changed = try files.filter { try Data(contentsOf: a.appending(path: $0)) != Data(contentsOf: b.appending(path: $0)) }
            let normal = try #require(changed.first { $0.hasSuffix(".png") }, "\(target.id)")
            #expect(changed.sorted() == [normal, "material-lab-export.json"].sorted() || changed == [normal], "\(target.id) \(changed)")
            let one = try pixels(a.appending(path: normal)), two = try pixels(b.appending(path: normal))
            #expect(one.width == two.width && one.rgba[0] == two.rgba[0] && one.rgba[2] == two.rgba[2], "\(target.id)")
            #expect(zip(one.rgba[1], two.rgba[1]).allSatisfy { $0 + $1 == 255 } && Set(one.rgba[1]).count > 4, "\(target.id)")
        }
        let note = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: place("down").appending(path: "origin.json")))
        #expect(note["data"]?["godot"] == ["normalY": "-y"] && note["data"]?["unreal"] == ["normalY": "-y"] && note["data"]?["glb"] == nil)
        #expect(try FileHash.sha256(of: place("up").appending(path: "Brick.pbrmaterial")) == (try await bench.only().sha256))
    }

    /// A profile that leaves the direction out gives every engine what it expects.
    @Test func withoutADirectionEveryEngineGetsItsOwn() async throws {
        let (bench, registry) = try await Self.bench()
        let file = bench.folder.appending(path: "engines.json"), open = ExportTarget.all.map(\.id).filter { !MaterialNormals.direction($0).isFixed }
        let json: JSONValue = ["name": "engines", "upAxis": "y", "units": "m", "layout": "{name}", "formats": ["material": .array(open.map(JSONValue.string))]]
        try json.data().write(to: file)
        let made = await export(bench, registry, ["profileFile": .string(file.path)])
        #expect(made.ok && made.warnings.isEmpty, "\(made)")
        let data = made.result["assets"]?.arrayValue?.first?["data"]
        #expect(open.count == 7 && data?["unreal"] == ["normalY": "-y"] && data?["godot"] == ["normalY": "+y"])
        let bundle = bench.project.url(of: try await bench.only())
        for format in open {
            let own = bench.folder.appending(path: "own-\(format)")
            try MaterialModule.write(bundle, format, to: own)
            #expect(try FileHash.sha256(of: own) == FileHash.sha256(of: bench.project.root.appending(path: "Exports/engines/Export/Brick/Brick-\(format)")), "\(format)")
        }
    }

    /// The shipped profiles once said +y. Without it they write the same files; only the origin tells the difference.
    @Test(arguments: ["generic", "blender"]) func shippedProfilesWriteWhatTheyDidWithPlusY(_ name: String) async throws {
        let (bench, registry) = try await Self.bench(["directx": true])
        try await expectSameWithPlusY(name, bench.project, bench.folder) { await self.export(bench, registry, $0) }
    }

    /// `profile` of material.export is only the name of the folder, so `green` decides, whatever a profile of that name says.
    @Test func greenWinsAgainstTheProfile() async throws {
        let (bench, _) = try await Self.bench()
        let file = bench.project.root.appending(path: "Profiles/down.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"name":"down","upAxis":"y","units":"m","normalY":"-y","formats":{"material":["unreal"]},"layout":"{name}"}"#.utf8).write(to: file)
        let made = try await bench.ok("material.export", ["material": "Brick", "format": "unreal", "profile": "down", "green": "up"])
        #expect(made.result["origin"]?["data"] == ["unreal": ["normalY": "+y"]])
        #expect(made.warnings.count == 1 && made.warnings[0].contains("engine normally expects -y"), "\(made.warnings)")
        let plain = try await bench.ok("material.export", ["material": "Brick", "format": "unreal"])
        #expect(plain.warnings.isEmpty && plain.result["origin"]?["data"] == ["unreal": ["normalY": "-y"]])
    }

    /// The app's form asks this before it fills in `green`, so it must say what the command does.
    @Test func fixesGreenMatchesTheCommand() async throws {
        let (bench, _) = try await Self.bench()
        for target in ExportTarget.all {
            let answer = await bench.answer("material.export", ["material": "Brick", "format": .string(target.id), "green": "up"])
            #expect(answer.error?.code == (MaterialModule.fixesGreen(target.id) ? "usage.notUsed" : nil), "\(target.id)")
        }
        #expect(ExportTarget.all.map(\.id).filter(MaterialModule.fixesGreen).sorted() == ["glb", "materialx", "minecraft-labpbr", "usdz"])
    }

    /// The same for one material by hand. Left out, every file is what Material Lab writes.
    @Test func greenByHand() async throws {
        let (bench, _) = try await Self.bench()
        func file(_ path: String) -> URL { bench.project.root.appending(path: "Exports/godot/\(path)") }
        let plain = try await bench.ok("material.export", ["material": "Brick", "format": "godot"])
        #expect(plain.result["origin"]?["data"] == ["godot": ["normalY": "+y"]] && plain.result["origin"]?["settings"] == ["format": "godot"])
        let up = try await bench.ok("material.export", ["material": "Brick", "format": "godot", "green": "up", "name": "Up"])
        #expect(try FileHash.sha256(of: file("Brick-godot")) == FileHash.sha256(of: file("Up-godot")) && up.ok)
        let down = try await bench.ok("material.export", ["material": "Brick", "format": "godot", "green": "down", "name": "Down"])
        #expect(down.result["origin"]?["data"] == ["godot": ["normalY": "-y"]] && down.result["origin"]?["settings"]?["green"] == "down")
        let names = try FileManager.default.contentsOfDirectory(atPath: file("Down-godot").path), normal = try #require(names.first { $0.hasSuffix("_normal.png") })
        let one = try pixels(file("Brick-godot/\(normal)")), two = try pixels(file("Down-godot/\(normal)"))
        #expect(zip(one.rgba[1], two.rgba[1]).allSatisfy { $0 + $1 == 255 })
        #expect(try String(contentsOf: file("Down-godot/material-lab-export.json"), encoding: .utf8).contains("DirectX"))
        #expect(await bench.answer("material.export", ["material": "Brick", "format": "glb", "green": "down"]).error?.code == "usage.notUsed")
    }

    /// The Blender check outside the tests uses this folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GT_EXPORT_SAMPLE"] != nil)) func keepASample() async throws {
        let (bench, registry) = try await Self.bench()
        #expect(await export(bench, registry, ["profile": "blender"]).ok)
        let out = URL(filePath: try #require(ProcessInfo.processInfo.environment["GT_EXPORT_SAMPLE"]))
        try FileManager.default.copyItem(at: bench.project.root.appending(path: "Exports/blender/Export"), to: out)
    }
}
