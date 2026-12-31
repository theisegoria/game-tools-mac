import AppKit
import Foundation
import GTCore
import GTShell
import SwiftUI
import Testing
@testable import GTApp

/// Keeps the list of recent projects out of the person's preferences.
private final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    override func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
}

@Suite(.serialized) @MainActor struct AppTests {
    private func state(_ place: Place, patience: Duration = .milliseconds(300)) throws -> AppState {
        return AppState(environment: place.environment(), defaults: MemoryDefaults(), patience: patience)
    }

    @Test func aLockedProjectSaysSo() async throws {
        let place = try await Place(); defer { place.clean() }
        let state = try state(place)
        let other = try await ProjectStore.open(at: place.project)
        let error = await #expect(throws: CommandError.self) { _ = try await state.session(at: place.project) }
        #expect(error?.code == "project.locked")
        await other.close()
        let session = try await state.session(at: place.project)
        // Another spelling of the same folder is the same project.
        #expect(try await state.session(at: place.project.appending(path: "../Courtyard")) === session)
        #expect(state.recents.count == 1)
        await state.windowClosed(session).value
        #expect(state.sessions.count == 1)
        await state.windowClosed(session).value
        #expect(state.sessions.isEmpty)
    }

    @Test func closingATabAsks() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let id = try await session.importHaptic()
        session.model.open(id)
        session.model.close(id)
        #expect(session.model.tabs.isEmpty && session.questions.isEmpty)

        session.model.open(id)
        try session.edit(id, mass: 3)
        session.model.close(id)
        #expect(session.model.tabs == [id])
        try session.choose("cancel")
        #expect(session.model.tabs == [id])
        session.model.close(id)
        try session.choose("save")
        try await until(5, "saved and closed") { session.model.tabs.isEmpty }
        #expect(session.unsaved.isEmpty)
        session.model.open(id)
        #expect(try session.mass(id) == 3)
        try session.edit(id, mass: 5)
        session.model.close(id)
        try session.choose("discard")
        #expect(session.model.tabs.isEmpty)
        session.model.open(id)
        #expect(try session.mass(id) == 3)
        await session.close()
    }

    @Test func closingTheWindowNeverLosesEdits() async throws {
        let place = try await Place(); defer { place.clean() }
        let state = try state(place)
        var shown: [URL] = []
        state.showProject = { shown.append($0) }
        var session = try await state.session(at: place.project)
        let id = try await session.importHaptic()
        session.model.open(id)
        try session.edit(id, mass: 3)
        // Closed without an answer: the window comes back with the edits.
        await state.windowClosed(session).value
        #expect(shown.count == 1)
        #expect(try await state.session(at: place.project) === session)
        #expect(try session.mass(id) == 3)

        // Save fails: it comes back too.
        let file = try #require(session.url(ofAsset: id))
        let good = try Data(contentsOf: file)
        try Data("{}".utf8).write(to: file)
        session.closeChoice = .save
        await state.windowClosed(session).value
        #expect(shown.count == 2)
        #expect(session.unsaved == [id])
        #expect(try Data(contentsOf: file) == Data("{}".utf8))
        try good.write(to: file)

        _ = try await state.session(at: place.project)
        session.closeChoice = .save
        await state.windowClosed(session).value
        #expect(state.sessions.isEmpty)
        session = try await state.session(at: place.project)
        session.model.open(id)
        #expect(try session.mass(id) == 3)
        try session.edit(id, mass: 9)
        session.closeChoice = .discard
        await state.windowClosed(session).value
        #expect(state.sessions.isEmpty)
    }

    /// `open -a`, the Dock and Open With.
    @Test func foldersFromOutsideOpen() async throws {
        let place = try await Place(); defer { place.clean() }
        let state = try state(place)
        let delegate = AppDelegate()
        delegate.state = state
        var shown: [URL] = [], welcomes = 0
        // At launch no window exists yet, so the folder waits.
        state.openFromOutside([place.project])
        state.showWelcome = { welcomes += 1 }
        state.showProject = { shown.append($0) }
        try await until(5, "the folder that waited") { shown == [place.project] }
        #expect(state.problem == nil && welcomes == 0)

        // Later, through the delegate. One that is no project gets a message, and the welcome window to show it in.
        let plain = place.folder.appending(path: "Plain")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        delegate.application(NSApplication.shared, open: [place.project, plain, try #require(URL(string: "https://example.com/project"))])
        try await until(5, "the message") { state.problem != nil }
        #expect(shown == [place.project, place.project] && welcomes == 1)
        #expect(state.problem?.code == "project.notFound" && state.problem?.message.contains("Plain") == true)

        // With a project open, the message appears in its window.
        let session = try await state.session(at: place.project)
        state.openFromOutside([plain])
        #expect(state.problem != nil && welcomes == 1)
        state.openFromOutside([place.project])
        #expect(state.problem == nil && shown.count == 3)
        await state.windowClosed(session).value
    }

    /// The bottom panel starts closed, opens for a job, and stays closed when the person closed it.
    @Test func thePanelOpensForJobs() async throws {
        let place = try await Place(); defer { place.clean() }
        var session = try await place.open()
        #expect(session.model.drawer == nil)
        func job(_ name: String) async throws -> Int {
            try await session.center.enqueue(JobRequest(command: "texture.train", input: [:], lane: .cpu, caller: .cli, sources: [], timeLimit: 60, diskEstimate: 0,
                                                        resultName: name, resultKind: "ntex", tool: "texture")).id
        }
        let first = try await job("One")
        await session.refreshNow()
        #expect(session.model.drawer == .jobs)
        session.model.drawer = .log
        let second = try await job("Two")
        await session.refreshNow()
        #expect(session.model.drawer == .log)
        session.model.drawer = nil
        let third = try await job("Three")
        await session.refreshNow()
        #expect(session.model.drawer == nil && session.model.jobs.count == 3)
        for id in [first, second, third] { session.perform(.cancelJob(id)) }
        try await until(20, "canceled") { session.model.jobs.allSatisfy { $0.state == .canceled } }
        await session.close()
        session = try await place.open()
        #expect(session.model.drawer == .jobs)
        await session.close()
    }

    @Test func quittingAsks() async throws {
        let place = try await Place(); defer { place.clean() }
        let state = try state(place)
        let session = try await state.session(at: place.project)
        #expect(state.quitQuestion == nil)
        let id = try await session.importHaptic()
        session.model.open(id)
        try session.edit(id, mass: 3)
        #expect(state.quitQuestion == .init(unsaved: ["Contacts"], jobs: 0))
        let file = try #require(session.url(ofAsset: id))
        let good = try Data(contentsOf: file)
        try Data("{}".utf8).write(to: file)
        #expect(await state.prepareToQuit(save: true) == false)
        #expect(state.sessions.count == 1)
        try good.write(to: file)
        #expect(await state.prepareToQuit(save: true))
        #expect(state.sessions.isEmpty)
        #expect(try Data(contentsOf: file) != good)
        #expect(AppState.QuitQuestion(unsaved: [], jobs: 2).message.contains("keep running"))
    }

    @Test func aRunningJobOutlivesTheSession() async throws {
        let place = try await Place(); defer { place.clean() }
        var session = try await place.open()
        let job = try await session.center.enqueue(JobRequest(command: "texture.train", input: [:], lane: .cpu, caller: .hand, sources: [], timeLimit: 60, diskEstimate: 0,
                                                             resultName: "Dummy", resultKind: "ntex", tool: "texture"))
        await session.refreshNow()
        #expect(session.runningJobs == 1)
        await session.close()
        session = try await place.open()
        #expect(session.model.jobs.first?.state == .queued)
        session.perform(.cancelJob(job.id))
        try await until(10, "canceled") { session.model.jobs.first?.state == .canceled }
        await session.close()
    }

    @Test func smallRules() {
        #expect(ProjectSession.freeName("Brick", taken: []) == "Brick")
        #expect(ProjectSession.freeName("Brick", taken: ["brick", "Brick 2"]) == "Brick 3")
        #expect(ProjectSession.freeName("Brick 2", taken: ["Brick 2"]) == "Brick 3")
        #expect(ProjectWatcher.scope(of: "/p/Assets/a/b.json", in: "/p") == .assets)
        #expect(ProjectWatcher.scope(of: "/p/.gametools/jobs/3/status.json", in: "/p") == .jobs)
        #expect(ProjectWatcher.scope(of: "/p/.gametools/staging/x", in: "/p") == [])
        let registry = AppState.registry
        #expect(registry.problems(plainText: Tools.plainText) == [])
        func asset(_ kind: String, _ tool: String) -> ShellAsset { ShellAsset(id: kind, name: kind, kind: kind, tool: tool, state: .current) }
        let material = asset("material", "material"), light = asset("light", "light"), bake = asset("lightbake", "light"), haptic = asset("haptic", "haptic")
        func likely(_ name: String, _ field: String, front: ShellAsset? = nil, _ assets: [ShellAsset]) -> String? {
            guard let command = registry.command(name), let field = command.input.fields.first(where: { $0.name == field }) else { return "no such field" }
            return CommandFormModel.likely(for: field, of: command, front: front, among: assets)
        }
        #expect(likely("material.export", "material", [material, light, bake]) == "material")
        #expect(likely("texture.train", "material", front: light, [material, light]) == "material")
        #expect(likely("light.export", "bake", front: light, [material, light, bake]) == "lightbake")
        #expect(likely("light.bake", "light", front: bake, [light, bake]) == "light" && likely("light.inspect", "light", front: bake, [light, bake]) == "lightbake")
        #expect(likely("haptic.export", "rules", [haptic, light]) == "haptic" && likely("haptic.export", "rules", [light]) == nil)
        let two = [material, ShellAsset(id: "second", name: "second", kind: "material", tool: "material", state: .current)]
        #expect(likely("material.export", "material", two) == nil && likely("material.export", "material", front: two[1], two) == "second")
        #expect(AssetFacts.words("error") == "Failure" && AssetFacts.words("maxPixel") == "Max pixel")
        #expect(ProjectSession.importCommand(for: URL(filePath: "/x/a.jpg"), registry: registry).0 == "material.import")
        #expect(ProjectSession.importCommand(for: URL(filePath: "/x/a.hapticrules"), registry: registry).0 == "asset.import")
    }

    private func splits(in view: NSView) -> [NSSplitView] {
        view.subviews.flatMap { [$0 as? NSSplitView].compactMap(\.self) + splits(in: $0) }
    }

    /// Everything the app does before its first window, except loading itself. More tools must not make it slow.
    @Test func startsQuickly() async throws {
        let place = try await Place(); defer { place.clean() }
        let begin = ContinuousClock.now
        let registry = CommandRegistry(modules: AppState.registry.modules)
        let commands = ContinuousClock.now - begin
        let state = AppState(environment: SessionEnvironment(registry: registry, worker: place.idleWorker, catalog: .standard()), defaults: MemoryDefaults())
        let model = ContinuousClock.now - begin
        let view = NSHostingView(rootView: WelcomeView(state: state))
        view.layoutSubtreeIfNeeded()
        let setup = ContinuousClock.now - begin
        // Loading: the command line links the same modules and kits. The first run may wait for the system's own check.
        _ = try await launch(helper, ["version"])
        let load = ContinuousClock.now
        _ = try await launch(helper, ["version"])
        print("STARTUP commands \(commands), with app state \(model), with the welcome view \(setup); command line \(ContinuousClock.now - load)")
        #expect(setup < .seconds(1))
        #expect(try #require(LaunchTime.processStart) < .now)
    }

    // MARK: The built app, which is never started

    @Test func theAppHoldsItsHelperAndText() async throws {
        let version = try await launch(helper, ["version"])
        #expect(version.code == 0 && version.out.contains("Haptic Composer"), "\(version.out)")
        let resources = builtApp.appending(path: "Contents/Resources")
        for name in ["NeuralTextureStudio_NeuralTextureKit.bundle", "default.metallib", "LICENSE", "TerrainShaders.bundle", "ThreeCaves.json",
                     "LightShaders.bundle", "Gallery.nlightproject", "Runtime/nlight_decoder.h", "SkinResources.bundle", "VoxelShaders.bundle", "MotionShaders.bundle",
                     "mannequin.nbsbody", "mannequin.nbsshade", "MotionRuntime",
                     "FaceShaders.bundle", "FaceResources.bundle/Contents/Resources/S11.glb", "FaceResources.bundle/Contents/Resources/S11-LICENSE.txt"] {
            #expect(FileManager.default.fileExists(atPath: resources.appending(path: name).path), "\(name) is missing")
        }
        let signed = try await launch(URL(filePath: "/usr/bin/codesign"), ["--verify", "--deep", "--strict", builtApp.path])
        #expect(signed.code == 0, "\(signed.out)")
    }

    /// The Mac must know each tool's own files.
    @Test func everyFileTypeIsDeclared() throws {
        let app = try #require(Bundle(url: builtApp))
        let types = try #require(app.infoDictionary?["UTImportedTypeDeclarations"] as? [[String: Any]])
        let known = types.flatMap { ($0["UTTypeTagSpecification"] as? [String: [String]])?["public.filename-extension"] ?? [] }
        #expect(Set(known).isSuperset(of: ["hapticrules", "hapticreview", "terrainproject", "groundscan", "nlightproject", "lightreference",
                                              "nskinproject", "svoproject", "svobake", "svo", "voxelscan", "nmotionproject", "motioncapture",
                                              "faceproject", "facecapture"]))
        // Folders may be opened with the app, but the Finder stays their usual one.
        let documents = try #require(app.infoDictionary?["CFBundleDocumentTypes"] as? [[String: Any]])
        #expect(documents.contains { $0["LSItemContentTypes"] as? [String] == ["public.folder"] && $0["LSHandlerRank"] as? String == "Alternate" })
        #expect(Set(app.localizations) == ["en", "ja"])
        #expect(app.bundleIdentifier == "io.github.theisegoria.gametools" && app.infoDictionary?["CFBundleShortVersionString"] as? String == "0.1")
    }

    /// Text that is only known at run time, which the compiler can't collect.
    @Test func everyCommandIsTranslated() throws {
        let app = try #require(Bundle(url: builtApp))
        var keys = Set<String>()
        for module in AppState.registry.modules { keys.formUnion(module.descriptor.licenseNotes) }
        for command in AppState.registry.commands {
            keys.insert(command.summary)
            for field in command.input.fields { keys.insert(field.summary); keys.insert(AssetFacts.words(field.name)) }
        }
        let folder = try #require(app.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: "ja"))
        let table = try #require(NSDictionary(contentsOf: folder) as? [String: String])
        let missing = keys.filter { table[$0] == nil }.sorted()
        #expect(missing.isEmpty, "\(missing.joined(separator: "\n"))")
    }

    /// Draws the whole window in memory. Set GT_PICTURES to a folder to keep the pictures.
    @Test func theWindowFitsASmallScreen() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await place.open()
        let id = try await session.importHaptic()
        // The smallest window, which is 620 high under its title bar and toolbar, and an ordinary one.
        for (name, width, height) in [("board-small", 980.0, 672.0), ("board", 1280, 800), ("board-dark", 1280, 800), ("editor-small", 980, 672), ("editor", 1280, 800)] {
            if name == "editor-small" {
                session.model.open(id)
                _ = session.model.asset(id).flatMap(session.model.editor)
                try await until(5, "room for the editor") { !session.model.inspectorIsOpen }
                #expect(session.model.editorHasInspector)
            }
            // A new window each time: columns don't finish moving in a window that is never shown.
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            if name.hasSuffix("dark") { window.appearance = NSAppearance(named: .darkAqua) }
            let view = NSHostingView(rootView: ProjectContent(session: session))
            window.contentView = view
            defer { window.contentView = nil }
            #expect(view.fittingSize.width <= width && view.fittingSize.height <= height, "\(name): \(view.fittingSize)")
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .seconds(0.6))
            view.layoutSubtreeIfNeeded()
            #expect(view.frame.width <= width && view.frame.height <= height, "\(view.frame)")
            // A column that doesn't fit is pushed out of the window or cut off.
            for split in splits(in: view) {
                let frame = split.convert(split.bounds, to: view)
                #expect(frame.minX >= -1 && frame.maxX <= width + 1, "\(name): \(frame)")
                for column in split.arrangedSubviews where !split.isSubviewCollapsed(column) && column.frame.width > 1 {
                    #expect(column.frame.minX >= -1 && column.frame.maxX <= split.bounds.width + 1, "\(name): \(column.frame) in \(split.bounds)")
                }
            }
            #expect(!window.isVisible)
            guard let folder = ProcessInfo.processInfo.environment["GT_PICTURES"] else { continue }
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "\(name).png"))
        }
        session.model.active = nil
        // The person's own choice was never touched.
        try await until(5, "inspector is back") { session.model.inspectorIsOpen }
        #expect(!session.model.editorHasInspector)
        await session.close()
    }
}
