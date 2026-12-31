import Foundation
import GTCore
import NeuralLightStudioCompanionFormat
import StudioKit

extension LightModule {
    /// A room from the Light Reference iPhone app: its walls and furniture become the scene, and its lamps the lights.
    public static let captures = [CaptureImporter(fileExtension: CaptureBundle.fileExtension, isFolder: true, kind: kindID) { capture, name, work in
        let bundle = try CaptureBundle(url: capture)
        guard bundle.manifest.file(LightReferenceInfo.roomPath) != nil else {
            throw CommandError("light.noRoom", "\(capture.lastPathComponent) has photos but no scanned room, and a light project needs one.",
                               next: "Scan the room in the iPhone app and send the capture again.")
        }
        // The same project as light.create makes from a scene and its lights.
        var next = Project()
        next.name = name
        next.inputName = LightReferenceInfo.roomPath
        next.input = try bundle.data(LightReferenceInfo.roomPath)
        _ = try Engine.scenePreview(next, coverage: false)
        var warnings: [String] = [], lamps = 0
        if bundle.manifest.file(LightReferenceInfo.lightsPath) != nil {
            let data = try bundle.data(LightReferenceInfo.lightsPath)
            if try !RoomGLTF.readLamps(data).isEmpty {
                let found = try Project.sceneLights(gltf: data)
                try next.setLights(found.lights)
                lamps = found.lights.count
                warnings = found.skipped.map { "Skipped a light: \($0)" }
            }
        }
        if lamps == 0 { warnings.append("The capture has no lamps, so the project uses the tool's two sample lights.") }
        warnings.append("The project holds the room and its lamps. The photos stay in \(capture.lastPathComponent), so keep it to compare the light with them.")
        let file = work.appending(path: "Import.\(Studio.projectExtension)")
        try LightFile(data: next.encoded()).history.encoded().write(to: file, options: .withoutOverwriting)
        return CaptureResult(file: file, captureID: bundle.manifest.captureId,
                               settings: ["lamps": .int(lamps), "shots": .int(LightReferenceInfo.shots(bundle.manifest).count)], warnings: warnings)
    }]
}
