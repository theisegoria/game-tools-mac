import Foundation
import GTCore
import MaterialLabKit

extension MaterialModule {
    /// A surface from the Material Capture iPhone app. The maps are made again here from its picture and settings, as in Material Lab.
    public static let captures = [CaptureImporter(fileExtension: "pbrcapture", isFolder: false, kind: kindID) { capture, name, work in
        // The tool's limit, before the file is read into memory.
        guard try capture.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 <= MaterialBundle.maximumCaptureBytes else { throw MaterialBundleError.tooLarge }
        let found = try MaterialBundle.inspectCapture(Data(contentsOf: capture)), id = found.captureID.uuidString.lowercased()
        let envelope = work.appending(path: "capture.pbrcapture"), picture = work.appending(path: "capture.png")
        try found.sanitizedEnvelope.write(to: envelope)
        try found.sourcePNG.write(to: picture)
        let recipe = MaterialBundle.recipe(fromCaptureEnvelope: envelope) ?? MaterialEngine.defaultRecipe(for: .flat)
        let source = MaterialSource(id: "capture:\(id)", url: picture, semanticLabel: name, category: found.category, origin: .cameraInbox,
                                    reviewStatus: "capture estimate", originalEnvelopeURL: nil)
        let made = try await make(source, recipe, size: found.pixelWidth, in: work)
        return CaptureResult(file: made.bundle, captureID: id, settings: [
            "label": .string(found.semanticLabel), "category": .string(found.category), "size": .int(found.pixelWidth),
            "pictureSHA256": .string(made.sourceSHA256), "recipe": try JSONValue(encoding: recipe),
        ], warnings: made.warnings + ["The maps were made again from the picture in the capture. The original photo stays in \(capture.lastPathComponent), so keep it."])
    }]
}
