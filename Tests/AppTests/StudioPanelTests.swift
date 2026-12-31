import AppKit
import Foundation
import FaceAnimationStudioKit
import Testing
import enum VoxelOctreeBakerKit.EngineOutput
@testable import ClothEditor
@testable import FaceEditor
@testable import HapticEditor
@testable import LightEditor
@testable import MotionEditor
@testable import SkinEditor
@testable import TerrainEditor
@testable import VoxelEditor

/// Every save panel of the hosted tools: which ones go to an export command, and which stay as they are. No panel comes up.
@MainActor @Suite(.serialized) struct StudioPanelTests {
    /// Each editor has its own type for the uses, because the editors can't share a module.
    private static let uses: [String: [String: String]] = [
        "cloth": ClothEditor.savePanels.mapValues { "\($0)" }, "face": FaceEditor.savePanels.mapValues { "\($0)" },
        "haptic": HapticEditor.savePanels.mapValues { "\($0)" }, "light": LightEditor.savePanels.mapValues { "\($0)" },
        "motion": MotionEditor.savePanels.mapValues { "\($0)" }, "skin": SkinEditor.savePanels.mapValues { "\($0)" },
        "terrain": TerrainEditor.savePanels.mapValues { "\($0)" }, "voxel": VoxelEditor.savePanels.mapValues { "\($0)" }]
    private static let folders = ["cloth": "Neural Cloth Studio/Sources/NeuralClothStudio", "face": "Face Animation Studio/App", "haptic": "Haptic Composer/App",
                                  "light": "Neural Light Studio/App", "motion": "Neural Motion Studio/App", "skin": "Neural Skin Studio/App",
                                  "terrain": "Terrain Studio/App", "voxel": "Voxel Octree Baker/App"]

    /// The file and the function around each `NSSavePanel()`, as `#fileID` and `#function` give them.
    private func places(in folder: URL, without left: Set<String>) throws -> Set<String> {
        var found: Set<String> = []
        let start = /^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:private|fileprivate|static|public|internal|override|nonisolated|mutating)\s+)*(?:func\s+(\w+)|var\s+(\w+)\s*:\s*some\s)/
        let files = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
        for file in files where file.pathExtension == "swift" && !left.contains(file.lastPathComponent) {
            var function = "?"
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false) {
                if let match = line.firstMatch(of: start) { function = String(match.1 ?? match.2 ?? "?") }
                if line.contains("NSSavePanel()"), !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { found.insert("\(file.lastPathComponent) \(function)") }
            }
        }
        return found
    }

    /// A tool that gets a new save panel fails here until someone says where it belongs.
    @Test func everySavePanelIsInItsEditorsList() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../..").standardizedFileURL
        for (tool, folder) in Self.folders {
            let target = try String(contentsOf: root.appending(path: "targets/\(tool).yml"), encoding: .utf8)
            // The files that the target leaves out.
            let left = Set(target.matches(of: /excludes:\s*\[([^\]]*)\]/).flatMap { $0.1.matches(of: /\w+\.swift/).map { String($0.0) } })
            let found = try places(in: root.deletingLastPathComponent().appending(path: folder), without: left)
            let listed = Set(try #require(Self.uses[tool]).keys)
            #expect(found.count >= 4, "\(tool): the scan finds nothing any more")
            #expect(found.subtracting(listed).isEmpty, "\(tool): no entry in savePanels")
            #expect(listed.subtracting(found).isEmpty, "\(tool): the tool has no such panel any more")
        }
    }

    /// The names that the studios give their files, and what our form gets from them.
    @Test func gameFilesGoToTheExportCommand() throws {
        func haptic(_ name: String) -> [String: String]? { let p = HapticEditor.NSSavePanel(file: "HapticEditor/Editor.swift", function: "save(_:)"); p.nameFieldStringValue = name; return HapticEditor.gameExport(p) }
        #expect(haptic("Contacts.tactilelibrary") == [:] && haptic("Contacts-metal.tactilepattern") == nil)

        func light(_ name: String) -> [String: String]? { let p = LightEditor.NSSavePanel(file: "LightEditor/Editor.swift", function: "save(package:)"); p.nameFieldStringValue = name; return LightEditor.gameExport(p) }
        #expect(light("Room.nlight") == ["format": "nlight"] && light("Room") == ["format": "folder"])

        func skin(_ name: String) -> [String: String]? { let p = SkinEditor.NSSavePanel(file: "SkinEditor/Editor.swift", function: "save(_:)"); p.nameFieldStringValue = name; return SkinEditor.gameExport(p) }
        #expect(skin("Arm.nskinmodel") == ["format": "nskinmodel"] && skin("Arm Elastic Skin") == ["format": "elastic"] && skin("Arm Surface cache") == ["format": "cloth"])
        #expect(skin("Arm-reference.obj") == ["format": "obj"] && skin("Arm-preview.obj") == nil && skin("Runtime") == nil)

        let cloth = ClothEditor.NSSavePanel(file: "ClothEditor/ContentView.swift", function: "exportUSD(_:)")
        cloth.nameFieldStringValue = "Sleeve.usda"
        #expect(ClothEditor.gameExport(cloth) == ["format": "usda"])

        let terrain = TerrainEditor.NSSavePanel(file: "TerrainEditor/Editor.swift", function: "save(_:)")
        terrain.nameFieldStringValue = "Valley.maps"
        #expect(TerrainEditor.gameExport(terrain) == ["format": "maps"])
        #expect(TerrainEditor.gameExport(TerrainEditor.NSSavePanel(file: "TerrainEditor/TraversalWorkspace.swift", function: "save(_:)")) == ["format": "traversal", "maxGrade": "35", "maxDepth": "450"])

        func voxel(_ choice: Any?) -> [String: String]? { VoxelEditor.gameExport(VoxelEditor.NSSavePanel(choice, file: "VoxelEditor/EngineExportSheet.swift", function: "chooseDestination()")) }
        #expect(voxel(VoxelOctreeBakerKit.EngineOutput.density(factor: 4, occupancy: true)) == ["format": "density", "factor": "4", "occupancy": "true"])
        #expect(voxel(VoxelOctreeBakerKit.EngineOutput.farfield(level: 5, merged: false)) == ["format": "farfield", "level": "5", "merge": "false"])
        #expect(voxel(VoxelOctreeBakerKit.EngineOutput.occluders(cap: 900)) == ["format": "occluders", "cap": "900"] && voxel(nil) == nil)
        let octree = VoxelEditor.NSSavePanel(file: "VoxelEditor/Editor.swift", function: "save(_:)")
        octree.nameFieldStringValue = "Rock.svo"
        #expect(VoxelEditor.gameExport(octree) == ["format": "svo"])
        octree.message = "Choose an older stream."
        #expect(VoxelEditor.gameExport(octree) == nil)
    }

    /// The person's own head goes along with the track.
    @Test func theHeadOfAFaceGoesAlong() throws {
        let examples = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../Face Animation Studio").standardizedFileURL
        let files = try #require(FileManager.default.enumerator(at: examples, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { !$0.path.contains("/build/") }
        func panel(_ choice: Any?) -> FaceEditor.NSSavePanel {
            let panel = FaceEditor.NSSavePanel(choice, file: "FaceEditor/Editor.swift", function: "save(_:target:)")
            panel.nameFieldStringValue = "Hero.glb"
            return panel
        }
        #expect(FaceEditor.gameExport(panel(nil)) == ["format": "glb"])
        let sample = try #require(files.first { $0.lastPathComponent == "S11.glb" })
        let known = try FaceEditor.openRig(sample)
        #expect(FaceEditor.gameExport(panel(FaceEditor.RigExport(known, .source))) == ["format": "glb", "head": "s11", "lipContact": "source", "blinkContact": "source"])
        // Our form can't write a head it has no file of, so the tool's own panel stays.
        let unknown = try FaceRig(contentsOf: sample)
        #expect(FaceEditor.gameExport(panel(FaceEditor.RigExport(unknown, .source))) == nil)
    }

    /// The panel hands the choice over and answers as if it had been cancelled. In every doubt it is the real one.
    @Test func onlyAKnownGameFileLeavesThePanel() throws {
        let requests = VoxelEditor.EditorRequests()
        var asked: [[String: String]] = [], shown: [String] = []
        let old = VoxelEditor.EditorRequests.front
        VoxelEditor.EditorRequests.front = requests
        VoxelEditor.NSSavePanel.answer = { shown.append($0.place); return URL(filePath: "/dev/null/nothing") }
        defer { VoxelEditor.EditorRequests.front = old; VoxelEditor.NSSavePanel.answer = nil }
        func press(_ file: String, _ function: String, _ choice: Any? = nil, name: String = "") -> VoxelEditor.NSSavePanel {
            let panel = VoxelEditor.NSSavePanel(choice, file: file, function: function)
            panel.nameFieldStringValue = name
            _ = panel.runModal()
            return panel
        }
        // Nobody listens yet, so nothing is lost: the tool's panel comes up.
        #expect(press("VoxelEditor/Editor.swift", "save(_:)", name: "Rock.svo").url != nil && shown.count == 1)

        requests.onExport = { asked.append($0) }
        requests.product = { URL(filePath: "/bakes/Rock") }
        let handed = press("VoxelEditor/Editor.swift", "save(_:)", name: "Rock.svo")
        #expect(handed.isHandedOver && handed.url == nil && asked == [["format": "svo", "product": "/bakes/Rock"]] && shown.count == 1)
        // A report, a game file without a command, an unknown choice and a place nobody listed.
        for (file, function) in [("SurfaceCoverageSheet.swift", "save()"), ("IrradianceSheet.swift", "save()"), ("EngineExportSheet.swift", "chooseDestination()"), ("New.swift", "save()")] {
            let panel = press("VoxelEditor/" + file, function)
            #expect(!panel.isHandedOver && panel.url != nil, "\(file)")
        }
        #expect(shown.count == 5 && asked.count == 1)
    }
}

/// Fewer frames while a job of the GPU lane runs, in this app or anywhere else.
@MainActor @Suite(.serialized) struct PreviewPaceTests {
    @Test func aJobOfAnyProgramSlowsPlaybackDown() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "gt-pace-\(UUID().uuidString)"), lock = folder.appending(path: "gpu.lock")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { FaceEditor.PreviewPace.watch(nil); try? FileManager.default.removeItem(at: folder) }

        // No file yet, and none is made.
        #expect(!FaceEditor.PreviewPace.isHeld(lock) && !FileManager.default.fileExists(atPath: lock.path))
        let file = open(lock.path, O_RDWR | O_CREAT, 0o600)
        try #require(file >= 0)
        defer { close(file) }
        #expect(!FaceEditor.PreviewPace.isHeld(lock))
        try #require(flock(file, LOCK_EX | LOCK_NB) == 0)
        #expect(FaceEditor.PreviewPace.isHeld(lock))
        // Looking takes nothing away from the worker.
        let second = open(lock.path, O_RDWR)
        defer { close(second) }
        #expect(flock(second, LOCK_EX | LOCK_NB) != 0)

        FaceEditor.PreviewPace.watch(lock)
        let now = ContinuousClock.now
        #expect(!FaceEditor.PreviewPace.mayDraw(since: now) && FaceEditor.PreviewPace.mayDraw(since: now - .milliseconds(70)))
        try #require(flock(file, LOCK_UN) == 0)
        // It looks again a second later.
        #expect(FaceEditor.PreviewPace.gpuIsBusy)
        try await Task.sleep(for: .milliseconds(1050))
        #expect(!FaceEditor.PreviewPace.gpuIsBusy && FaceEditor.PreviewPace.mayDraw(since: .now))

        // The pause between two frames, as the other studios take it.
        func time(_ body: () async throws -> Void) async rethrows -> Duration { let start = ContinuousClock.now; try await body(); return ContinuousClock.now - start }
        MotionEditor.PreviewPace.watch(lock)
        defer { MotionEditor.PreviewPace.watch(nil) }
        #expect(try await time { try await MotionEditor.PreviewPace.pause(.milliseconds(16)) } < .milliseconds(60))
        try #require(flock(file, LOCK_EX | LOCK_NB) == 0)
        MotionEditor.PreviewPace.watch(lock)
        #expect(try await time { try await MotionEditor.PreviewPace.pause(.milliseconds(16)) } >= .milliseconds(66))
        #expect(try await time { try await MotionEditor.PreviewPace.pause(until: .now + .milliseconds(16)) } >= .milliseconds(66))
        #expect(try await time { try await MotionEditor.PreviewPace.pause(.milliseconds(200)) } >= .milliseconds(200))
    }
}
