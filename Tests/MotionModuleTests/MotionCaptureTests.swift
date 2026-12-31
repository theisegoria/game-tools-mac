import Foundation
import GTCore
import NeuralMotionStudioCompanionFormat
import NeuralMotionStudioKit
import Testing
@testable import MotionModule

extension MotionModuleTests {
    @Test func aMotionCaptureBecomesAMotionProject() async throws {
        // A made-up walk from the tool's own generator.
        let walk = examples.deletingLastPathComponent().appending(path: "iOS/Fixtures/walk.motioncapture", directoryHint: .isDirectory)
        let folder = try CaptureFolder(), bundle = try CaptureBundle.open(walk)
        let motion = try #require(bundle.manifest.file(role: "motion"))
        let made = try await checkCapture(walk, damaged: folder.damaged(walk, motion.path), by: MotionModule.self, kind: "motion", asset: "motion")
        let ours = try MotionFile(made.stored)
        #expect(try ours.project.input == bundle.data(role: "motion") && ours.project.name == "Taken" && ours.history.references.isEmpty && ours.clips.count == 1)
        #expect(made.settings["capture"]?.stringValue == bundle.manifest.captureId && made.settings["joints"]?.intValue == bundle.manifest.studio.jointCount)
        #expect(made.settings["performer"] == nil, "it can be a person's name")
    }
}
