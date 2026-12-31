import AppKit
import HapticComposerKit
import MetalKit
import FaceAnimationStudioKit
import SwiftUI
import Synchronization
import TerrainStudioKit
import Testing
@testable import HapticEditor
@testable import FaceEditor
@testable import FaceModule
@testable import TerrainEditor

private typealias Tool = FaceAnimationStudioKit.Engine
private typealias FaceProject = FaceAnimationStudioKit.Project
private typealias FaceHistory = FaceAnimationStudioKit.HistoryTimeline

private let tools = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardizedFileURL
private let examples = tools.appendingPathComponent("Face Animation Studio/Examples")

/// A window that is never shown.
@MainActor private final class Offscreen {
    let window: NSWindow
    init(_ view: AnyView) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: 1100, height: 700))
    }
    func settle(_ seconds: Double = 0.8) async {
        window.contentView?.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .seconds(seconds))
        window.contentView?.layoutSubtreeIfNeeded()
    }
    func picture() throws -> NSBitmapImageRep {
        let view = try #require(window.contentView)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }
    func colors() throws -> Int {
        let picture = try picture()
        var colors = Set<String>()
        for x in stride(from: 0, to: picture.pixelsWide, by: 7) {
            for y in stride(from: 0, to: picture.pixelsHigh, by: 7) { if let c = picture.colorAt(x: x, y: y) { colors.insert("\(c)") } }
        }
        return colors.count
    }
    /// The Metal view the editor made, which shows that its shaders loaded and its mesh arrived.
    var metalView: MTKView? {
        func find(_ view: NSView?) -> MTKView? { view.flatMap { v in v as? MTKView ?? v.subviews.lazy.compactMap { find($0) }.first } }
        return find(window.contentView)
    }
}

/// A temporary folder that goes away with the test.
private final class Desk: Sendable {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gt-face-editor-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: folder) }
    func copy(_ path: URL, as name: String) throws -> URL {
        let file = folder.appendingPathComponent(name)
        try FileManager.default.copyItem(at: path, to: file)
        return file
    }
    func sample() throws -> URL { try copy(examples.appendingPathComponent("Sample.faceproject"), as: "Hello.faceproject") }
}

@MainActor private func edit(_ host: FaceEditorHost, _ undo: UndoManager, intensity: Double) throws {
    let document = try #require(host.model.document)
    var next = document.project
    next["intensity"] = intensity
    document.change(next, undo: undo, name: "Set Intensity")
    #expect(document.historyIssue == nil)
}

@MainActor private func metalView() -> MTKView {
    let view = MTKView(frame: NSRect(x: 0, y: 0, width: 256, height: 256))
    view.isPaused = true
    view.enableSetNeedsDisplay = true
    view.colorPixelFormat = .bgra8Unorm_srgb
    view.depthStencilPixelFormat = .depth32Float
    view.framebufferOnly = false
    view.autoResizeDrawable = false
    view.drawableSize = CGSize(width: 256, height: 256)
    return view
}

@Suite(.serialized) @MainActor struct FaceEditorTests {
    @Test func rendersEditsUndoesAndSaves() async throws {
        let desk = try Desk(), file = try desk.sample(), original = try Data(contentsOf: file), undo = UndoManager()
        let host = try FaceEditorHost(url: file, undoManager: undo)
        var changes = 0
        host.onChange = { changes += 1 }
        let screen = Offscreen(host.view)
        await screen.settle(2)
        #expect(!host.isDirty)
        #expect(try host.takeSnapshot().encoded() == original)
        #expect(try screen.colors() > 20)
        try save(screen, "face-editor")

        host.model.document?.enableHistory()
        try edit(host, undo, intensity: 0.5)
        try edit(host, undo, intensity: 0.25)
        await screen.settle()
        #expect(changes > 0 && host.isDirty)
        #expect(undo.undoActionName == "Set Intensity")
        undo.undo()
        #expect(host.model.document?.project["intensity"] == 0.5)
        #expect(undo.canRedo)

        let snapshot = try host.takeSnapshot(), data = try snapshot.encoded()
        try data.write(to: file, options: .atomic)
        try host.markSaved(snapshot)
        #expect(!host.isDirty)
        #expect(try FaceProject.read(data)["intensity"] == 0.5)
        var history = try FaceHistory(data: data, tool: FaceAnimationStudioKit.Studio.cli)
        try history.verify()
        #expect(history.enrolled && history.steps.count == 2 && history.cursor == 1)
        try history.redo()
        #expect(try FaceProject.read(history.current)["intensity"] == 0.25)
        host.close()
        #expect(!undo.canUndo && !undo.canRedo)
        #expect(!screen.window.isVisible && !NSApp.isActive)
    }

    /// Real frames: the tool's meshes, shaders and drawing code. The window pictures above don't include Metal content.
    @Test func drawsFrames() throws {
        let renderer = FaceEditor.Renderer(), session = try Tool.Session(FaceProject())
        for mode in FaceEditor.Engine.modes.indices { #expect(try Set(renderer.offscreen(session.preview(mode: mode, time: 0.25).mesh)).count > (mode == 2 ? 2 : 100), "mode \(mode)") }
        // The textured head, from the bundle that the tool's menu reads.
        let url = try #require(FaceEditor.Bundle.main.url(forResource: "S11", withExtension: "glb")), rig = try FaceRig(contentsOf: url)
        #expect(rig.supportsS11Contact)
        let pixels = try renderer.offscreen(session.preview(rig: rig, time: 0.25, fit: .fitted).mesh)
        #expect(Set(pixels).count > 1000)
        try keep(pixels, "face-s11")
        for (name, type) in [("Sorrel", "gltf"), ("RigGrid", "gltf")] { #expect(FaceEditor.Bundle.main.url(forResource: name, withExtension: type) != nil, "\(name)") }
        #expect(try FaceHead.named("s11")?.rig.supportsS11Contact == true, "the module finds the same bundle")
    }

    /// The editor opens with the tool's line drawing. Its 3D mask and its heads show in this Metal view.
    @Test func theMetalViewportWorksInAWindow() async throws {
        let mesh = try Tool.Session(FaceProject()).preview(mode: 0, time: 0.25).mesh
        var issue: String?
        let screen = Offscreen(AnyView(OrbitViewport(mesh: mesh, revision: 1, camera: .constant(Camera())) { issue = $0 }))
        await screen.settle()
        let view = try #require(screen.metalView)
        #expect(view.device != nil && view.delegate is FaceEditor.Renderer && issue == nil)
    }

    @Test func opensTheToolsOwnHistory() async throws {
        let desk = try Desk(), file = try desk.copy(examples.appendingPathComponent("History.faceproject"), as: "Old.faceproject")
        var kit = try FaceHistory(data: Data(contentsOf: file), tool: FaceAnimationStudioKit.Studio.cli)
        var project = try FaceProject.read(kit.current)
        project["intensity"] = 0.77
        try kit.record(project.encoded(), op: "Written by the kit")
        let written = try kit.encoded()
        try written.write(to: file)

        let undo = UndoManager(), host = try FaceEditorHost(url: file, undoManager: undo), screen = Offscreen(host.view)
        await screen.settle()
        #expect(!host.isDirty)
        #expect(try host.takeSnapshot().encoded() == written)
        #expect(undo.undoActionName == "Written by the kit")
        undo.undo()
        #expect(host.isDirty && host.model.document?.history?.cursor == kit.cursor - 1)
        try host.reload()
        #expect(!host.isDirty && undo.undoActionName == "Written by the kit")
        host.close()
    }

    @Test func badFilesChangeNothing() throws {
        let desk = try Desk(), file = try desk.sample(), undo = UndoManager()
        let host = try FaceEditorHost(url: file, undoManager: undo)
        try edit(host, undo, intensity: 0.5)
        try Data("{}".utf8).write(to: file)
        #expect(throws: (any Error).self) { try host.reload() }
        #expect(host.model.document?.project["intensity"] == 0.5 && undo.canUndo)
        #expect(throws: (any Error).self) { try FaceEditorHost(url: file, undoManager: UndoManager()) }
        host.close()
    }

    /// The call behind the editor's "Embed Speech" button.
    @Test func voiceFilesOfNPCVoiceAreRefusedClearly() throws {
        func number<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        func wave(float: Bool) -> Data {
            let width = float ? 4 : 2, count = Int(24000 * (try! Tool.Session(FaceProject()).duration))
            var data = Data("RIFF".utf8) + number(UInt32(36 + count * width)) + Data("WAVEfmt ".utf8) + number(UInt32(16)) + number(UInt16(float ? 3 : 1)) + number(UInt16(1))
            data += number(UInt32(24000)) + number(UInt32(24000 * width)) + number(UInt16(width)) + number(UInt16(width * 8)) + Data("data".utf8) + number(UInt32(count * width))
            return data + Data(count: count * width)
        }
        do {
            _ = try FaceEditor.Engine.attachingSpeech(wave(float: true), named: "line.wav", to: FaceProject())
            Issue.record("a float WAV was accepted")
        } catch { #expect(error.localizedDescription.contains("NPCVoice"), "\(error)") }
        let ours = try FaceEditor.Engine.attachingSpeech(wave(float: false), named: "line.wav", to: FaceProject())
        #expect(try ours == Tool.attachingSpeech(wave(float: false), named: "line.wav", to: FaceProject()) && ours.speechData != nil)
    }

    /// The same bytes as the tool's own exports, from the calls behind the editor's Export menu.
    @Test func exportsMatchTheToolsOwn() async throws {
        let desk = try Desk(), project = FaceProject()
        for format in ["facetrack", "json", "csv", "gltf", "glb"] {
            let ours = desk.folder.appendingPathComponent("Ours.\(format)"), theirs = desk.folder.appendingPathComponent("Theirs.\(format)")
            try await FaceEditor.Engine.exportEditor(project, as: format, to: ours) { (nil, nil) }
            try Tool.export(project, to: theirs)
            #expect(try Data(contentsOf: ours) == Data(contentsOf: theirs), "\(format)")
        }
        // The editor's rig export writes the head alone. The credit stays inside the file.
        let url = try #require(FaceEditor.Bundle.main.url(forResource: "S11", withExtension: "glb")), head = desk.folder.appendingPathComponent("Head.glb")
        try FaceRig(contentsOf: url).export(project, to: head, fit: .fitted)
        #expect(try Data(contentsOf: head).range(of: Data("Sample head S-11 by FaceNinja (https://faceninja.net/), CC BY 4.0".utf8)) != nil)
    }

    @Test func textComesFromTheApp() throws {
        let japanese = try #require(Foundation.Bundle.main.path(forResource: "ja", ofType: "lproj").flatMap { Foundation.Bundle(path: $0) })
        let english = try #require(Foundation.Bundle.main.path(forResource: "en", ofType: "lproj").flatMap { Foundation.Bundle(path: $0) })
        func text(_ key: String) -> String { japanese.localizedString(forKey: key, value: nil, table: nil) }
        #expect(text("Morph Rig") != "Morph Rig" && text("Frame range") == "フレーム" && text("Reaction type") == "種類")
        #expect(FaceEditor.Bundle.main.localizedString(forKey: "Morph Rig", value: "Morph Rig", table: nil) == "Morph Rig")
        #expect(text("Landforms…") == "地形を選択…")
        for table in [english, japanese] {
            let label = table.localizedString(forKey: "Try Textured Bust · S-11", value: nil, table: nil)
            #expect(label.contains("FaceNinja") && label.contains("CC BY 4.0"), "the credit shows where the head is chosen")
            let voice = table.localizedString(forKey: "NPCVoice is not linked. Open a speech-info file and attach its spoken WAV.", value: nil, table: nil)
            #expect(voice.contains("NPCVoice") && voice.contains("24 kHz") && !voice.contains("linked"))
        }
        for command in FaceModule.commands {
            #expect(text(command.summary) != command.summary, "\(command.name)")
            for field in command.input.fields { #expect(text(field.summary) != field.summary, "\(command.name).\(field.name)") }
        }
        for note in FaceModule.descriptor.licenseNotes { #expect(text(note) != note && text(note).contains("https://creativecommons.org/licenses/by/4.0/")) }
    }

    /// Hosting alone must not touch settings, files or a game link.
    @Test func hostingHasNoSideEffects() async throws {
        let desk = try Desk(), file = try desk.sample(), before = try Data(contentsOf: file)
        let settings = UserDefaults.standard.persistentDomain(forName: Foundation.Bundle.main.bundleIdentifier!) ?? [:]
        let host = try FaceEditorHost(url: file, undoManager: UndoManager()), screen = Offscreen(host.view)
        await screen.settle(1.5)
        host.onSend = { Issue.record("Saving sent to a game.") }
        try host.markSaved(host.takeSnapshot())
        #expect(!host.isDirty)
        let after = UserDefaults.standard.persistentDomain(forName: Foundation.Bundle.main.bundleIdentifier!) ?? [:]
        #expect(Set(after.keys).subtracting(settings.keys).isEmpty, "\(after.keys)")
        host.close()
        #expect(try Data(contentsOf: file) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: desk.folder.path).count == 1)
    }
}

/// The app holds all three tools. They share type names, shader names and source files, so this looks for mix-ups.
@Suite(.serialized) @MainActor struct ThreeEditorsTests {
    @Test func threeEditorsWorkSideBySide() async throws {
        let desk = try Desk(), run = try desk.sample()
        let rules = try desk.copy(tools.appendingPathComponent("Haptic Composer/Examples/Sample.hapticrules"), as: "Contacts.hapticrules")
        let land = try desk.copy(tools.appendingPathComponent("Terrain Studio/Examples/Sample.terrainproject"), as: "Land.terrainproject")
        let undo = [UndoManager(), UndoManager(), UndoManager()]
        let haptic = try HapticEditorHost(url: rules, undoManager: undo[0]), terrain = try TerrainEditorHost(url: land, undoManager: undo[1])
        let face = try FaceEditorHost(url: run, undoManager: undo[2])
        let screens = [Offscreen(haptic.view), Offscreen(terrain.view), Offscreen(face.view)]
        for screen in screens { await screen.settle(1.5) }
        for screen in screens { #expect(try screen.colors() > 20) }
        #expect(screens[1].metalView?.delegate is TerrainEditor.Renderer)

        // An edit in one leaves the others alone.
        try edit(face, undo[2], intensity: 0.5)
        #expect(face.isDirty && !haptic.isDirty && !terrain.isDirty && undo[2].canUndo && !undo[0].canUndo && !undo[1].canUndo)

        // None reads another's file.
        for other in [rules, land] { #expect(throws: (any Error).self) { try FaceEditorHost(url: other, undoManager: UndoManager()) } }
        #expect(throws: (any Error).self) { try HapticEditorHost(url: run, undoManager: UndoManager()) }
        #expect(throws: (any Error).self) { try TerrainEditorHost(url: run, undoManager: UndoManager()) }
        haptic.close(); terrain.close(); face.close()
    }

    @Test func eachEditorLoadsItsOwnShaders() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let app = try #require(device.makeDefaultLibrary()), own = try #require(faceShaderLibrary(device)), terrain = try #require(terrainShaderLibrary(device))
        #expect(Set(own.functionNames).isSuperset(of: ["sceneVertex", "sceneFragment", "portraitVertex", "portraitFragment"]))
        #expect(!app.functionNames.contains("portraitVertex") && !terrain.functionNames.contains("portraitVertex"))
        try FaceEditor.Renderer().prepare(metalView())
        try TerrainEditor.Renderer().prepare(metalView())
        try HapticEditor.Renderer().prepare(metalView())
    }

    /// Swift puts the module in every class name. A class that didn't would be defined twice.
    @Test func noClassIsDefinedTwice() throws {
        var count: UInt32 = 0
        let path = try #require(Foundation.Bundle.main.executablePath), list = try #require(objc_copyClassNamesForImage(path, &count))
        defer { free(list) }
        let names = (0..<Int(count)).map { String(cString: list[$0]) }
        #expect(names.count > 15 && Set(names).count == names.count)
        #expect(Set([NSStringFromClass(FaceEditor.Renderer.self), NSStringFromClass(TerrainEditor.Renderer.self), NSStringFromClass(HapticEditor.Renderer.self)]).count == 3)
    }

    @Test func sharedCodeKeepsItsOwnIdentity() throws {
        #expect(FaceEditor.StudioDocument.readableContentTypes != TerrainEditor.StudioDocument.readableContentTypes)
        #expect(Set([FaceAnimationStudioKit.Studio.identifier, TerrainStudioKit.Studio.identifier, HapticComposerKit.Studio.identifier]).count == 3)
        let data = try FaceProject().encoded()
        #expect(throws: (any Error).self) { try TerrainStudioKit.Project.read(data) }
        #expect(throws: (any Error).self) { try HapticComposerKit.Project.read(data) }
    }
}

/// Set GT_PICTURE_DIR to look at the pictures.
@MainActor private func save(_ screen: Offscreen, _ name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["GT_PICTURE_DIR"] else { return }
    try screen.picture().representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
}

private func keep(_ pixels: [UInt32], _ name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["GT_PICTURE_DIR"] else { return }
    let side = Int(Double(pixels.count).squareRoot()), space = CGColorSpace(name: CGColorSpace.sRGB)!
    let data = pixels.withUnsafeBytes { Data($0) }
    let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: space,
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                        provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
}
