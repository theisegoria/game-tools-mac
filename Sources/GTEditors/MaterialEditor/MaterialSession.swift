import AppKit
import GTCore
import MaterialLabKit
import Observation
import SwiftUI

/// One open material. Edits preview at once and are never written here; when the person lets go, all of them together
/// become one `material.derive` command. Keep one session per open asset and call `update` when the project changes.
@MainActor @Observable public final class MaterialSession {
    public enum Phase: Equatable { case loading, ready, failed(String) }
    public enum Mode: String, CaseIterable, Identifiable, Sendable { case solid, flat; public var id: Self { self } }

    public private(set) var context: EditorContext
    public private(set) var phase = Phase.loading
    /// The settings on screen, which may be ahead of the file.
    public private(set) var recipe = MaterialRecipe.empty
    public private(set) var preview: DerivedMaterial?
    /// 0...1 while the preview is being worked out.
    public private(set) var progress: Double?
    /// The command is running.
    public private(set) var isSaving = false
    public private(set) var problem: CommandError?
    private(set) var previewProblem: String?
    private(set) var file: MaterialFile?

    // What the preview shows. Never part of the material.
    var mode = Mode.solid
    var map = MaterialMapKind.albedo
    var shape = PreviewShape.sphere
    var lighting = PreviewEnvironment.studio
    var surface = PreviewSurface()
    var showsTiles = false
    /// Whether the advanced controls are open.
    public var advanced = false

    struct Work {
        var open: @Sendable (URL) async throws -> MaterialFile = { url in try await Task.detached { try MaterialFile(url) }.value }
        var derive: @Sendable (MaterialSource, MaterialRecipe, Int, @escaping @Sendable (Float) -> Void) async throws -> DerivedMaterial = {
            try await MaterialEngine.derive(source: $0, recipe: $1, size: $2, progress: $3)
        }
        /// The kit's sliders don't say when a drag ends, so ask whether the button is still down.
        var isPressing: @MainActor () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
        /// Typing and arrow keys: this long without a change counts as letting go.
        var settle = Duration.milliseconds(400)
    }
    private struct Shown: Equatable { let recipe: MaterialRecipe; let size: Int; let base: String }

    @ObservationIgnored private let work: Work
    @ObservationIgnored private var saved = MaterialRecipe.empty
    @ObservationIgnored private var shown: Shown?
    @ObservationIgnored private var making: Shown?
    @ObservationIgnored private var deriving: Task<Void, Never>?
    @ObservationIgnored private var ticket = 0
    @ObservationIgnored private var loading = 0
    @ObservationIgnored private var letGo: Task<Void, Never>?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var isClosed = false

    public convenience init(_ context: EditorContext) { self.init(context, work: Work()) }

    init(_ context: EditorContext, work: Work) {
        self.context = context; self.work = work
        Task { await read() }
    }

    /// For previews: everything is already there.
    init(_ context: EditorContext, file: MaterialFile, preview: DerivedMaterial) {
        self.context = context; work = Work(); self.file = file; self.preview = preview
        saved = file.recipe; recipe = file.recipe; phase = .ready
        shown = Shown(recipe: recipe, size: Self.fullSize(file), base: file.baseColour)
    }

    // MARK: From the app

    /// Tell the session about the project's newest state. It reads the files again only if they changed.
    public func update(_ next: EditorContext) {
        let changed = next.asset.sha256 != context.asset.sha256 || next.url != context.url
        context = next
        // A running command reads them itself when it ends.
        if changed, !isSaving { Task { await read() } }
    }

    /// Sends a waiting edit at once. Call it before the project closes. Returns why an edit could not be saved, or nil.
    @discardableResult
    public func flush() async -> CommandError? {
        letGo?.cancel(); letGo = nil
        let before = failures
        repeat {
            // After close() nothing takes what is being read, so the phase would stay at loading.
            while isSaving || (phase == .loading && !isClosed) { try? await Task.sleep(for: .milliseconds(20)) }
            await save()
        } while phase == .ready && hasEdits
        // Its files can't be read, so there is nothing to save it into.
        if case .failed(let why) = phase, hasEdits {
            recipe = saved
            return CommandError("material.failed", String(localized: "The change could not be saved."), next: why)
        }
        return failures == before ? nil : problem
    }
    public var hasUnsavedEdit: Bool { isSaving || letGo != nil || hasEdits }
    private var hasEdits: Bool { !change.input(from: saved, to: recipe).isEmpty }

    /// Its tab is closed. Stops working out the preview.
    public func close() {
        isClosed = true
        letGo?.cancel(); letGo = nil
        // What is being read now is not taken any more.
        loading += 1
        stopDeriving()
    }

    public func dismissProblem() { problem = nil }
    func retry() { phase = .loading; Task { await read() } }

    // MARK: Editing

    /// A later change writes the slider as 0, and then only the origin still knows that the base colour was evened out.
    var change: RecipeChange {
        RecipeChange(evenedOut: file?.evenedOut ?? false || context.asset.origin?.settings["baseColorEvened"]?.boolValue == true)
    }
    /// What the inspector's dots and reset buttons compare with.
    var baseline: MaterialRecipe { change.start(recipe.materialPreset ?? RecipeChange.name(recipe.preset), from: saved) }
    var presetName: String { recipe.materialPreset ?? RecipeChange.name(recipe.preset) }

    func edit(_ next: MaterialRecipe) {
        guard phase == .ready, next != recipe else { return }
        recipe = next
        let pressing = work.isPressing()
        refresh(live: pressing)
        letGo?.cancel()
        letGo = Task {
            do {
                if !work.isPressing() { try await Task.sleep(for: work.settle) }
                while work.isPressing() { try await Task.sleep(for: .milliseconds(25)) }
            } catch { return }
            guard !Task.isCancelled else { return }
            letGo = nil
            await save()
        }
    }
    func choose(preset: String) { edit(change.start(preset, from: recipe)) }

    private func save() async {
        // One at a time. The running command picks up later edits when it ends.
        guard phase == .ready, !isSaving else { return }
        let input = change.input(from: saved, to: recipe)
        refresh(live: false)
        guard !input.isEmpty else { return }
        isSaving = true; problem = nil
        let sent = recipe
        var request = input
        request["material"] = .string(context.asset.id)
        let answer = await context.run("material.derive", .object(request))
        isSaving = false
        guard answer.ok else {
            problem = answer.error ?? CommandError("material.failed", String(localized: "The change could not be saved."))
            failures += 1
            // Go back to what the file holds, and drop the edit that failed.
            letGo?.cancel(); letGo = nil
            recipe = saved
            await load()
            return
        }
        if let changed = answer.result["asset"].flatMap({ try? JSONDecoder().decode(Asset.self, from: $0.data()) }) {
            context = EditorContext(asset: changed, url: context.url, sources: context.sources, jobs: context.jobs, run: context.run, open: context.open)
        }
        saved = sent
        await load()
        if letGo == nil, hasEdits { await save() }
    }

    // MARK: Reading

    /// Reads the files, and then sends edits that could not be sent while the files could not be read.
    private func read() async {
        await load()
        if letGo == nil, hasEdits { await save() }
    }
    /// Reads the files. Edits that are not sent yet stay, on top of what was read.
    private func load() async {
        loading += 1
        let mine = loading
        do {
            let next = try await work.open(context.url)
            guard mine == loading else { return }
            let edits = change.input(from: saved, to: recipe)
            file = next
            saved = next.recipe
            recipe = edits.isEmpty ? saved : change.apply(edits, to: saved)
            phase = .ready
            refresh(live: false)
        } catch {
            guard mine == loading else { return }
            stopDeriving()
            phase = .failed(error.localizedDescription)
        }
    }

    // MARK: Preview

    private static func fullSize(_ file: MaterialFile) -> Int { min(file.size, 1024) }

    /// While dragging, a running preview may finish, so the picture keeps moving; the next one uses the newest settings.
    /// Otherwise it is stale and is stopped.
    private func refresh(live: Bool) {
        guard let file, !isClosed else { return }
        if live, deriving != nil { return }
        let full = Self.fullSize(file)
        let next = Shown(recipe: recipe, size: live ? min(full, 512) : full, base: file.baseColour)
        guard next != making else { return }
        guard next != shown else { stopDeriving(); return }
        stopDeriving()
        let mine = ticket
        making = next
        progress = 0
        deriving = Task {
            let report: @Sendable (Float) -> Void = { value in
                Task { @MainActor [weak self] in if let self, self.ticket == mine, self.deriving != nil { self.progress = Double(value) } }
            }
            let result: Result<DerivedMaterial, any Error>
            do { result = .success(try await work.derive(file.source, next.recipe, next.size, report)) } catch { result = .failure(error) }
            // Something newer was started since.
            guard mine == ticket else { return }
            deriving = nil; making = nil; progress = nil
            switch result {
            case .success(let made):
                preview = made; shown = next; previewProblem = nil
                if made.maps[map] == nil { map = .albedo }
            case .failure(let error): previewProblem = error.localizedDescription; return
            }
            if recipe != next.recipe { refresh(live: work.isPressing()) }
        }
    }
    private func stopDeriving() { ticket += 1; deriving?.cancel(); deriving = nil; making = nil; progress = nil }
}

/// What a `.pbrmaterial` folder holds. Reads only.
struct MaterialFile: Sendable {
    let source: MaterialSource
    let recipe: MaterialRecipe
    let size: Int
    /// Hash of the base colour, which everything else is made from.
    let baseColour: String
    let evenedOut: Bool
    /// Maps made by hand or by combining materials. Changing a setting replaces them.
    let hasOwnMaps: Bool
    let usedLearnedModel: Bool

    init(_ url: URL) throws {
        let opened = try MaterialBundle.openMaterialBundle(url)
        var recipe = opened.recipe
        // Older files name no weight. The learned model is never used here.
        recipe.guideNormalWeight = 0
        let manifest = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url.appending(path: "manifest.json")))
        source = opened.source; self.recipe = recipe
        size = manifest["maps"]?["albedo"]?["width"]?.intValue ?? 1024
        baseColour = manifest["maps"]?["albedo"]?["sha256"]?.stringValue ?? UUID().uuidString
        evenedOut = (manifest["recipe"]?["albedo_equalize"]?.doubleValue ?? 0) > 0
        hasOwnMaps = manifest["authored_inputs"] != nil || manifest["source"]?["source_kind"]?.stringValue == "derived_bundle"
        usedLearnedModel = manifest["guide_normals"]?["weights_sha256"]?.stringValue.map { $0 != "unknown" } ?? false
    }
}
