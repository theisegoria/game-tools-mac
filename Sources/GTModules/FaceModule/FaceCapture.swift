import enum CompanionFormat.WAV
import FaceAnimationStudioKit
import Foundation
import GTCore

extension FaceModule {
    /// A take from the Face Capture iPhone app. A face project holds a line of speech and no recorded face, so it gets the take's voice, words, language
    /// and emotion. The line has the take's length and no mouth shapes: a capture doesn't say which sounds are spoken when.
    public static let captures = [CaptureImporter(fileExtension: CaptureImport.fileExtension, isFolder: true, kind: kindID) { capture, name, work in
        let take = try CaptureImport.read(capture), report = take.report
        let length = try take.speech.map { let wave = try WAV.decode($0); return Double(wave.samples.count) / Double(wave.sampleRate) } ?? take.duration
        var next = Project()
        next.input = try JSONEncoder().encode(JSONValue.object(["duration": .number(length), "visemes": [], "phonemeTrack": []]))
        next.inputName = "Silent.speech-info.json"
        next.language = report.language
        next["emotion"] = Double(Engine.emotions.firstIndex(of: report.emotion) ?? 0)
        next.emotionText = EmotionText(report.prompt)
        if let speech = take.speech { next = try Engine.attachingSpeech(speech, named: "speech24k.wav", to: next) }
        next.name = name
        _ = try Engine.Session(next)
        let file = work.appending(path: "Import.\(Studio.projectExtension)")
        try FaceFile(new: next).history.encoded().write(to: file, options: .withoutOverwriting)
        var warnings = ["The recorded face movement is not in the project, because a face project cannot hold it. Keep \(capture.lastPathComponent) and open it in \(Studio.name) to use the movement."]
        warnings.append(take.speech == nil ? "The project holds the words and emotion of the take. Its mouth stays closed until it gets a timed line."
            : "The project holds the voice, words and emotion of the take. Its mouth stays closed until it gets a timed line.")
        return CaptureResult(file: file, captureID: report.captureId,
                             settings: ["duration": .number(length), "capturedFrames": .int(report.capturedFrames), "voice": .bool(take.speech != nil)], warnings: warnings)
    }]
}
