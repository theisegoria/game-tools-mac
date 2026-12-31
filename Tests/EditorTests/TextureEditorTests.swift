import Foundation
import GTCore
import NeuralTextureKit
import SwiftUI
import Testing
import TextureModule
@testable import StudioEditors

@Suite(.serialized) @MainActor struct TextureEditorTests {
    typealias Sample = TextureSample
    static let scanned: CommandAnswer = CommandAnswer(command: "texture.scan", output: CommandOutput([
        "trainable": true, "size": 1024, "problems": [], "channels": [["channel": "albedo"], ["channel": "normal"], ["channel": "roughness"]],
    ]))

    private func context(_ desk: Desk, _ asset: Asset = Sample.material, _ jobs: [JobStatus] = [], sources: [String: URL] = [:]) -> EditorContext {
        EditorContext(asset: asset, url: URL(filePath: "/nowhere"), sources: sources, jobs: jobs, run: desk.run, open: { desk.opened.append($0) })
    }
    private func session(_ desk: Desk, _ asset: Asset = Sample.material, _ jobs: [JobStatus] = []) -> TextureSession {
        TextureSession(context(desk, asset, jobs)) { _, _ in TextureSample.comparisonForTests }
    }

    @Test func goesThroughEveryState() async throws {
        let desk = Desk()
        desk.answers["texture.scan"] = Self.scanned
        let s = session(desk)
        #expect(s.stage == .none)
        try await waitUntil("the maps are read") { s.scan != nil }
        #expect(try await draw(TextureEditor(session: s)) > 3)

        for state in [JobState.waitingForApproval, .queued] {
            let job = Sample.job(state)
            s.update(context(desk, Sample.material, [job]))
            #expect(s.stage == .waiting(job))
            #expect(try await draw(TextureEditor(session: s)) > 3)
        }
        for step in [25, 50, 50, 75] { s.update(context(desk, Sample.material, [Sample.job(.running, Double(step) / 100, step: step)])) }
        #expect(s.losses.map(\.step) == [25, 50, 75])
        if case .running = s.stage {} else { Issue.record("should be running") }
        #expect(try await draw(TextureEditor(session: s)) > 3)

        let failed = Sample.job(.failed, error: CommandError("texture.trainingFailed", "It failed."))
        s.update(context(desk, Sample.material, [failed]))
        #expect(s.stage == .failed(failed))
        #expect(try await draw(TextureEditor(session: s)) > 3)
        s.startOver()
        #expect(s.stage == .none)

        let stopped = Sample.job(.canceled, id: 2)
        s.update(context(desk, Sample.material, [failed, stopped]))
        #expect(s.stage == .canceled(stopped))
        #expect(try await draw(TextureEditor(session: s)) > 3)

        let done = Sample.job(.done, 1, id: 3, asset: "d")
        s.update(context(desk, Sample.material, [failed, stopped, done]))
        #expect(s.stage == .done && s.trained == "d")
        #expect(try await draw(TextureEditor(session: s)) > 3)
        s.startOver()
        #expect(s.stage == .none)
    }

    @Test func otherMaterialsJobsDoNotCount() {
        let other = Asset(id: "z", name: "Other", kind: "material", tool: "material", path: "", sha256: "9", origin: nil)
        #expect(session(Desk(), other, [Sample.job(.running)]).stage == .none)
    }

    @Test func trainingAsksOnceWithTheSettings() async throws {
        let desk = Desk()
        desk.answers["texture.scan"] = Self.scanned
        let s = session(desk)
        #expect(!s.canTrain)
        try await waitUntil("the maps are read") { s.scan != nil }
        s.settings.preset = .compact; s.settings.length = .preview; s.settings.maxSize = 512; s.settings.name = " Wall "
        await s.train()
        #expect(desk.count("texture.train") == 1)
        let input = try #require(desk.asked.last?.input)
        #expect(input == ["material": "a", "name": "Wall", "preset": "compact", "length": "preview", "maxSize": 512])
        let names = Set(try #require(TextureModule.commands.first { $0.name == "texture.train" }).input.fields.map(\.name))
        #expect(names.isSuperset(of: ["material", "name", "preset", "length", "maxSize"]))

        await s.stop(Sample.job(.running, id: 7))
        #expect(desk.asked.last?.name == "job.cancel" && desk.asked.last?.input == ["job": 7])

        desk.answers["texture.train"] = CommandAnswer(command: "texture.train", error: CommandError("asset.exists", "That name is taken."))
        await s.train()
        #expect(s.problem?.code == "asset.exists")
        s.settings.name = "  "
        #expect(!s.canTrain)
    }

    @Test func sizeEstimateFollowsPresetAndSize() async throws {
        let desk = Desk()
        desk.answers["texture.scan"] = Self.scanned
        let s = session(desk)
        try await waitUntil("the maps are read") { s.scan != nil }
        let full = try #require(s.estimate(.quality)), compact = try #require(s.estimate(.compact))
        s.settings.maxSize = 512
        let small = try #require(s.estimate(.quality))
        #expect(compact < full && small < full)
        #expect(s.smallerSizes == [512, 256])
    }

    @Test func aTextureIsComparedAndMeasured() async throws {
        let desk = Desk()
        desk.answers["texture.scan"] = Self.scanned
        desk.answers["texture.report"] = CommandAnswer(command: "texture.report", output: CommandOutput([
            "meanPSNR": 37.5, "sameMaterial": false, "mips": [["mip": 0, "channels": [["channel": "albedo", "psnr": 36.25]]]],
        ]))
        let s = session(desk, Sample.texture)
        #expect(s.stage == .done)
        try await waitUntil("it is measured") { s.quality != nil && s.pictures != nil }
        #expect(s.quality == .init(mean: 37.5, channels: [.albedo: 36.25], sameMaterial: false))
        #expect(s.pictures?.original != nil && s.pictures?.difference != nil)
        for dark in [false, true] { #expect(try await draw(TextureEditor(session: s), dark: dark) > 20) }
        s.view = .difference
        #expect(try await draw(TextureEditor(session: s)) > 5)
        // Another run of the same material shows above the finished texture.
        let job = Sample.job(.running, 0.5, id: 4, step: 25)
        s.update(context(desk, Sample.texture, [job]))
        #expect(s.stage == .running(job))
        #expect(try await draw(TextureEditor(session: s)) > 3)
        #expect(desk.count("texture.report") == 1)
    }

    @Test func anUnreadableTextureSaysSo() async throws {
        let s = TextureSession(context(Desk(), Sample.texture))
        try await waitUntil("it fails") { s.comparisonProblem != nil }
        #expect(try await draw(TextureEditor(session: s)) > 3)
    }

    @Test func differenceIsBlackWhereNothingChanged() throws {
        let target = DemoMaterial.target(size: 32)
        let same = TextureComparison(layout: target.layout, extent: 32, decoded: target.texels, original: target.texels,
                                     facts: .init(size: 32, textureBytes: 1, sourceBytes: 1, bitsPerTexel: 1))
        let picture = try #require(same.pictures(.normal).difference)
        let bytes = try #require(picture.dataProvider?.data as Data?)
        #expect(stride(from: 0, to: bytes.count, by: 4).allSatisfy { bytes[$0] == 0 && bytes[$0 + 1] == 0 && bytes[$0 + 2] == 0 })
        #expect(same.pictures(.opacity).decoded == nil)
    }
}

extension TextureSample {
    nonisolated static let comparisonForTests: TextureComparison = {
        let target = DemoMaterial.target(size: 64)
        return TextureComparison(layout: target.layout, extent: 64, decoded: target.texels.map { min($0 + 0.03, 1) }, original: target.texels,
                                 facts: .init(size: 64, textureBytes: 10_000, sourceBytes: 90_000, bitsPerTexel: 4))
    }()
}
