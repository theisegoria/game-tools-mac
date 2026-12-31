import Foundation
import GTCore
import NeuralTextureKit
import Testing
@testable import TextureModule

@Suite(.serialized) struct TextureModuleTests {
    /// Short runs on the CPU: the same file every time, and no GPU.
    static func short(_ more: [String: JSONValue] = [:]) -> JSONValue {
        .object(["material": "Brick", "backend": "cpu", "steps": 30, "seed": 5].merging(more) { $1 })
    }

    @Test func commandListIsSound() {
        let registry = CommandRegistry(modules: [TextureModule.self])
        // A plain name, checked by folderName. Slashes are refused below.
        #expect(registry.problems(plainText: ["texture.decode.profile"]) == [])
        #expect(registry.commands.map(\.name) == ["decode", "inspect", "preview", "report", "scan", "train"].map { "texture.\($0)" })
    }

    @Test func versionMatchesTheLockFile() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let lock = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: root.appending(path: "tools.lock.json")))
        let tool = lock["tools"]?.arrayValue?.first { $0["id"] == "texture" }
        #expect(tool?["version"]?.stringValue == TextureModule.descriptor.toolVersion)
    }

    @Test func scanListsChannelsAndProblems() async throws {
        let bench = try await Bench()
        try await bench.addMaterial()
        let good = try await bench.ok("texture.scan", ["material": "Brick"]).result
        #expect(good["trainable"] == true && good["size"] == 64 && good["problems"] == [])
        #expect(good["channels"]?.arrayValue?.compactMap { $0["channel"]?.stringValue }.sorted() == ["albedo", "height", "normal", "roughness"])
        #expect(good["presets"]?.arrayValue?.count == 4)

        try await bench.addMaterial("Mixed", size: 100, roughnessSize: 50)
        let mixed = try await bench.ok("texture.scan", ["material": "Mixed"]).result
        #expect(mixed["trainable"] == true && mixed["size"] == 64 && mixed["problems"]?.arrayValue?.count == 2)

        try await bench.addMaterial("Tiny", size: 8)
        #expect(try await bench.ok("texture.scan", ["material": "Tiny"]).result["trainable"] == false)
        #expect(await bench.answer("texture.train", ["material": "Tiny"]).error?.code == "texture.notTrainable")
    }

    @Test func trainOnlyAsks() async throws {
        let bench = try await Bench()
        let material = try await bench.addMaterial()
        let dry = try await bench.ok("texture.train", ["material": "Brick", "length": "preview"], dryRun: true)
        #expect(dry.job == nil)
        #expect(await bench.jobs.asked.isEmpty)
        #expect(dry.warnings.contains { $0.contains("not resumed") })

        let a = try await bench.ok("texture.train", ["material": "Brick", "length": "preview", "seed": 9])
        #expect(a.job == 1)
        let request = try #require(await bench.jobs.asked.first)
        #expect(request.sources == [AssetSource(asset: material.id, sha256: material.sha256, role: "material")])
        #expect(request.lane == .gpu && request.resultKind == "ntex" && request.resultName == "Brick")
        #expect(request.input["material"]?.stringValue == material.id && request.input["seed"] == 9)
        #expect(request.timeLimit > 60 && request.timeLimit < 600 && request.diskEstimate > 0)
        #expect(TextureModule.train.summary.contains("not resumed"))
    }

    @Test func settingsMatchTheCommandLineTool() async throws {
        let bench = try await Bench()
        let folder = bench.project.url(of: try await bench.addMaterial())
        for length in TrainingLength.allCases {
            for preset in QualityPreset.allCases {
                var expected = TrainingSettings(density: preset.density, quality: length, size: 64)
                expected.hiddenWidth = preset.hiddenWidth
                expected.seed = 3
                let plan = try TrainingPlan(folder: folder, input: ["length": .string(length.rawValue), "preset": .string(preset.rawValue), "seed": 3])
                #expect(plan.settings == expected)
            }
        }
    }

    @Test func trainDecodeReportPreview() async throws {
        let bench = try await Bench()
        try await bench.addMaterial(settings: ["license": "CC0-1.0", "commercialUse": "yes"])
        let (asset, result) = try await bench.train(Self.short())
        #expect(try await bench.project.state(of: asset) == .current)
        #expect(asset.path.hasSuffix(".ntex"))

        // The size worked out beforehand holds.
        let size = try #require(try bench.project.url(of: asset).resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let asked = try #require(await bench.jobs.asked.first)
        #expect(asked.diskEstimate > 2 * size)

        let facts = try #require(try await bench.ok("texture.inspect", ["texture": .string(asset.id)]).result["facts"])
        #expect(facts["size"] == 64 && facts["mips"] == 3 && facts["channels"]?.arrayValue?.count == 4)

        let report = try await bench.ok("texture.report", ["texture": .string(asset.id)])
        #expect(report.result["sameMaterial"] == true)
        #expect(report.result["meanPSNR"]?.doubleValue == result.result["meanPSNR"]?.doubleValue)

        let input: JSONValue = ["texture": .string(asset.id), "mip": 1]
        _ = try await bench.ok("texture.decode", input, dryRun: true)
        #expect(bench.files("Exports").isEmpty)
        let decoded = try await bench.ok("texture.decode", input)
        #expect(decoded.outputs.count == 5)
        for file in decoded.outputs { #expect(try FileHash.sha256(of: bench.project.root.appending(path: file.path)) == file.sha256) }
        for file in decoded.outputs.dropLast() { #expect(TextureImage.extent(of: bench.project.root.appending(path: file.path))?.0 == 32) }
        #expect(decoded.result["origin"]?["commercialUse"] == "yes")
        #expect(decoded.result["origin"]?["sources"]?.arrayValue?.count == 2)
        #expect(await bench.answer("texture.decode", input).error?.code == "export.exists")
        for name in ["../out", "a/b", ".hidden"] {
            #expect(await bench.answer("texture.decode", ["texture": .string(asset.id), "profile": .string(name)]).error?.code == "usage.badName")
        }
        #expect(await bench.answer("texture.decode", ["texture": .string(asset.id), "mip": 7]).error?.code == "usage.outOfRange")

        let preview = try await bench.ok("texture.preview", ["texture": .string(asset.id), "channel": "height", "maxPixel": 40])
        let picture = try #require(preview.outputs.first)
        #expect(TextureImage.extent(of: bench.project.root.appending(path: picture.path))?.0 == 32)
        #expect(await bench.answer("texture.preview", ["texture": .string(asset.id), "channel": "emissive"]).error?.code == "usage.noSuchChannel")
        #expect(try TextureModule.assetKinds[0].preview(bench.project.url(of: asset), 64)?.isEmpty == false)

        // A material with other channels or size is refused instead of read past its end.
        try await bench.addMaterial("Small", size: 32)
        #expect(await bench.answer("texture.report", ["texture": .string(asset.id), "material": "Small"]).error?.code == "texture.mismatch")
    }

    @Test func aChangedMaterialMakesTheTextureOutOfDate() async throws {
        let bench = try await Bench()
        let material = try await bench.addMaterial(settings: ["commercialUse": "yes"])
        let (asset, _) = try await bench.train(Self.short())
        let other = try await bench.addMaterial("Other", size: 64, roughnessSize: 32)
        let staged = try await bench.project.stagingFolder().appending(path: "Brick.pbrmaterial")
        try FileManager.default.copyItem(at: bench.project.url(of: other), to: staged)
        _ = try await bench.project.replace(material.id, staged: staged, origin: nil, caller: .hand)
        #expect(try await bench.project.state(of: asset) == .outOfDate)
        let report = try await bench.ok("texture.report", ["texture": .string(asset.id)])
        #expect(report.result["sameMaterial"] == false && !report.warnings.isEmpty)
        #expect(try await bench.ok("texture.decode", ["texture": .string(asset.id)], dryRun: true).result["origin"]?["commercialUse"] == "unknown")
    }

    @Test func stoppingLeavesNothing() async throws {
        let bench = try await Bench()
        try await bench.addMaterial()
        _ = try await bench.ok("texture.train", Self.short(["steps": 100_000]))
        let request = try #require(await bench.jobs.asked.first)
        let seen = Reports()
        await #expect(throws: CancellationError.self) { _ = try await bench.work(request, seen: seen, stopAfter: 2) }
        // It ends at the report that saw the stop, not later. (Counted, because time depends on what else runs.)
        #expect(seen.count == 3)
        #expect(bench.files(".gametools/staging").allSatisfy { !$0.hasSuffix(".ntex") })
        #expect(seen.progress == seen.progress.sorted() && !seen.losses.isEmpty)
    }

    @Test func aFinishedTextureStaysWhenAStopComesLate() async throws {
        let bench = try await Bench()
        try await bench.addMaterial()
        _ = try await bench.ok("texture.train", Self.short())
        let request = try #require(await bench.jobs.asked.first)
        let late = try await bench.work(request, once: "\(request.resultName).ntex", stop: true)
        #expect(FileManager.default.fileExists(atPath: late.file.path) && late.result["meanPSNR"] != nil, "\(late.result)")
    }

    @Test func sameSeedSameFileOnTheCPU() async throws {
        let bench = try await Bench()
        try await bench.addMaterial()
        let one = try await bench.train(Self.short(["name": "One"])).asset
        let two = try await bench.train(Self.short(["name": "Two"])).asset
        let three = try await bench.train(Self.short(["name": "Three", "seed": 6])).asset
        #expect(one.sha256 == two.sha256 && one.sha256 != three.sha256)
        #expect(await bench.answer("texture.train", Self.short(["name": "one"])).error?.code == "asset.exists")
    }

    @Test func aBrokenFileIsRefused() async throws {
        let bench = try await Bench()
        let staged = try await bench.project.stagingFolder().appending(path: "Bad.ntex")
        try Data("not a texture".utf8).write(to: staged)
        _ = try await bench.project.add(staged: staged, name: "Bad", kind: "ntex", tool: "texture", origin: nil, caller: .hand)
        #expect(await bench.answer("texture.inspect", ["texture": "Bad"]).error?.code == "texture.unreadable")
        #expect(await bench.answer("texture.scan", ["material": "Bad"]).error?.code == "usage.wrongKind")
    }
}

private let cli = ProcessInfo.processInfo.environment["GT_TEXTURE_CLI"]
private let sample = ProcessInfo.processInfo.environment["GT_TEXTURE_MATERIAL"]

/// Compares with the separate `neural-texture`, on the CPU and, for one very short run, on the GPU.
/// Set TEST_RUNNER_GT_TEXTURE_CLI to its path and TEST_RUNNER_GT_TEXTURE_MATERIAL to a .pbrmaterial folder.
@Suite(.serialized, .enabled(if: cli != nil && sample != nil)) struct CommandLineComparisonTests {
    @Test(arguments: ["cpu", "gpu"]) func matchesTheCommandLineTool(backend: String) async throws {
        let bench = try await Bench()
        let source = URL(filePath: try #require(sample))
        let staged = try await bench.project.stagingFolder().appending(path: "Brick.pbrmaterial")
        try FileManager.default.copyItem(at: source, to: staged)
        let material = try await bench.project.add(staged: staged, name: "Brick", kind: "material", tool: "material", origin: nil, caller: .hand)
        let folder = bench.project.url(of: material)
        var hashes: [String] = [], quality: [Double] = []
        let target = try MaterialImporter.makeTarget(name: "x", sources: ChannelDetection.scan(folder: folder))
        for i in 1...2 {
            let file = bench.folder.appending(path: "cli\(i).ntex"), p = Process()
            p.executableURL = URL(filePath: try #require(cli))
            p.arguments = ["train", folder.path, "-o", file.path, "--length", "preview", "--seed", "7", "--backend", backend]
            p.standardOutput = FileHandle.nullDevice
            try p.run(); p.waitUntilExit()
            try #require(p.terminationStatus == 0)
            hashes.append(try FileHash.sha256(of: file))
            quality.append(QualityReport.measure(model: try NTEXFormat.read(file), against: target).meanPSNR())
        }
        let (asset, result) = try await bench.train(["material": "Brick", "length": "preview", "seed": 7, "backend": .string(backend)])
        let mine = try #require(result.result["meanPSNR"]?.doubleValue)
        print("COMPARE \(backend): CLI \(hashes.map { $0.prefix(12) }) dB \(quality); module \(asset.sha256.prefix(12)) dB \(mine)")
        if hashes[0] == hashes[1] { #expect(asset.sha256 == hashes[0]) } else {
            // The GPU gives a slightly different file each time, so compare the quality.
            #expect(abs(mine - (quality[0] + quality[1]) / 2) < 0.5)
        }
    }
}
