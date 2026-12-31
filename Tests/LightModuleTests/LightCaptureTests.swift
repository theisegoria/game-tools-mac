import Foundation
import GTCore
import NeuralLightStudioCompanionFormat
import NeuralLightStudioKit
import Testing
@testable import LightModule

extension LightModuleTests {
    private var room: URL { examples.appending(path: "LampCalibration/Room.lightreference") }

    /// The tool's sample capture, without some of its files.
    private func capture(_ folder: CaptureFolder, _ name: String, without left: Set<String>) throws -> URL {
        let source = try CaptureBundle(url: room), url = folder.url.appending(path: "\(name).lightreference", directoryHint: .isDirectory)
        let files = try source.manifest.files.filter { !left.contains($0.path) }.map { (path: $0.path, role: $0.role, data: try source.data($0.path)) }
        try CaptureBundle.write(to: url, files: files, manifest: source.manifest)
        return url
    }

    @Test func aLightReferenceBecomesALightProject() async throws {
        let folder = try CaptureFolder(), source = try CaptureBundle(url: room)
        let made = try await checkCapture(room, damaged: folder.damaged(room, "room.gltf"), by: LightModule.self, kind: "light", asset: "light")
        let ours = try LightFile(made.stored)
        #expect(try ours.project.input == source.data("room.gltf") && ours.project.name == "Taken" && ours.history.references.isEmpty)
        #expect(try ours.project.lights?.count == RoomGLTF.readLamps(source.data("lights.gltf")).count && made.settings["lamps"] == 2)
        #expect(made.settings["shots"]?.intValue == LightReferenceInfo.shots(source.manifest).count)
        #expect(try Engine.scenePreview(ours.project, coverage: false).sceneTriangles > 0)
    }

    @Test func aLightReferenceMayLackLampsButNotTheRoom() async throws {
        let folder = try CaptureFolder(), dark = try capture(folder, "Dark", without: ["lights.gltf"])
        let made = try await checkCapture(dark, damaged: folder.damaged(dark, "manifest.json"), by: LightModule.self, kind: "light", asset: "light")
        #expect(try LightFile(made.stored).project.lights == nil && made.settings["lamps"] == 0 && made.answer.warnings.count == 2)

        let b = try await Bench(), photos = try capture(folder, "Photos", without: ["room.gltf", "lights.gltf"])
        #expect(await b.run("asset.import", ["file": .string(photos.path)]).error?.code == "light.noRoom")
        #expect(await b.project.assets().isEmpty)
        await b.project.close()
    }
}
