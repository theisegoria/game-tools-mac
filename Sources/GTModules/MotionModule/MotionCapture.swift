import Foundation
import GTCore
import NeuralMotionStudioKit

extension MotionModule {
    /// A take from the Motion Capture iPhone app.
    public static let captures = [CaptureImporter(fileExtension: CaptureImport.bundleExtension, isFolder: true, kind: kindID) { capture, name, work in
        // The tool checks the take and puts a copy beside its project. Only the project goes on, without its link to that copy.
        let output = work.appending(path: "Take.\(Studio.projectExtension)")
        let take = try CaptureImport.importCapture(capture, project: output, appendToExisting: false)
        var next = try MotionFile(output).project
        next.name = name
        let file = work.appending(path: "Import.\(Studio.projectExtension)")
        try HistoryTimeline(data: next.encoded(), tool: Studio.cli).encoded().write(to: file, options: .withoutOverwriting)
        // Not the performer: that can be a person's name.
        return CaptureResult(file: file, captureID: take.captureId, settings: ["tracking": .string(take.source), "joints": .int(take.joints), "capturedFrames": .int(take.capturedFrames)], warnings:
            ["The project holds the movement. The raw tracking data and the rig stay in \(capture.lastPathComponent), so keep it."])
    }]
}
