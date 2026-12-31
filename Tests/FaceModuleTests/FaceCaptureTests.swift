import CompanionFixtures
import struct CompanionFormat.FaceCapture
import FaceAnimationStudioKit
import Foundation
import GTCore
import Testing
@testable import FaceModule

extension FaceModuleTests {
    @Test(arguments: [true, false]) func aFaceCaptureBecomesAFaceProject(_ voice: Bool) async throws {
        let folder = try CaptureFolder(), url = folder.url.appending(path: "Line.facecapture", directoryHint: .isDirectory)
        let take = try SyntheticFaceCapture.make(seconds: 4, audio: voice)
        try take.write(to: url)
        let made = try await checkCapture(url, damaged: folder.damaged(url, "frames.bin"), by: FaceModule.self, kind: "face", asset: "faceProject")
        #expect(made.settings["capture"]?.stringValue == take.captureId && made.settings["voice"] == .bool(voice))
        let ours = try FaceFile(made.stored), project = ours.project
        #expect(project.speechData == take.speech && project.language == take.studio.prompt.language && project.emotionText?.text == take.studio.prompt.text)
        #expect(made.facts["phonemes"] == 0 && abs((made.facts["duration"]?.doubleValue ?? 0) - 4) < 0.1 && ours.history.references.isEmpty)
        // The person is told that the movement is not in it.
        #expect(made.answer.warnings.first?.contains("face movement is not in the project") == true)
    }
}
