import CoreGraphics
import Foundation
import GTCore
import GTShell
import Observation

/// What the Versions sheet works on: the kept states of one asset, with a picture of each.
@MainActor @Observable final class VersionsSession: Identifiable {
    let asset: ShellAsset
    @ObservationIgnored let session: ProjectSession
    /// Newest first.
    private(set) var versions: [AssetVersion] = []
    /// By content. Versions with the same content share one.
    private(set) var pictures: [String: CGImage] = [:]
    /// The content the asset has now.
    private(set) var current: String?
    /// What the person types.
    var name = ""
    private(set) var problem: String?
    private(set) var isWorking = false
    /// False until the list was read, so that the sheet doesn't say too early that there are none.
    private(set) var isRead = false
    /// The one the person wants to remove, while the sheet asks.
    var removing: AssetVersion?
    @ObservationIgnored private var work: Task<Void, Never>?

    /// nil for a linked file, which is not in the project, and for an asset that is gone.
    init?(asset id: String, session: ProjectSession) {
        guard let asset = session.model.asset(id), session.records[id].map({ !$0.isLinked }) == true else { return nil }
        self.asset = asset; self.session = session
    }

    var canKeep: Bool { !isWorking && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// Not with unsaved edits: the person sees those, and wants to go back from them.
    func isCurrent(_ version: AssetVersion) -> Bool { version.sha256 == current && !session.model.unsaved.contains(asset.id) }

    /// Reads the list and makes the pictures that are missing.
    func read() async {
        do {
            current = try await session.store.asset(asset.id).sha256
            versions = try await session.store.versions(of: asset.id)
            isRead = true
        } catch { problem = ProjectSession.words(error); return }
        work?.cancel()
        work = Task { await makePictures() }
    }
    /// Tests wait for the pictures.
    func finishPictures() async { await work?.value }
    func close() { work?.cancel() }

    private func makePictures() async {
        guard let kind = session.environment.registry.assetKinds.first(where: { $0.id == asset.kind }) else { return }
        for version in versions where pictures[version.sha256] == nil {
            guard !Task.isCancelled else { return }
            let url = session.store.url(of: version)
            let made = await Task.detached(priority: .utility) { AssetDetails.read(url, kind: kind, maxPixel: 256).picture }.value
            if let made { pictures[version.sha256] = made }
        }
    }

    /// Unsaved edits belong to what the person sees, so they are saved first.
    func keep() async -> Bool {
        guard canKeep else { return false }
        let done = await act("asset.keep", ["asset": .string(asset.id), "name": .string(name)])
        if done { name = "" }
        return done
    }

    /// Unsaved edits are saved first, as a step of their own, so Undo finds them again.
    @discardableResult func goBack(to version: AssetVersion) async -> Bool {
        await act("asset.restore", ["asset": .string(asset.id), "version": .string(version.id)])
    }

    @discardableResult func remove(_ version: AssetVersion) async -> Bool {
        await act("asset.forgetVersion", ["asset": .string(asset.id), "version": .string(version.id)], saving: false)
    }

    private func act(_ command: String, _ input: JSONValue, saving: Bool = true) async -> Bool {
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        problem = nil
        if saving, await !saveEdits() {
            problem = String(localized: "Your edits could not be saved, so nothing was started.")
            return false
        }
        let answer = await session.run(command, input: input)
        if let error = answer.error { problem = ProjectSession.words(error) }
        await session.refreshNow()
        await read()
        return answer.ok
    }

    /// Saves what the asset's editor holds. An export of one asset asks for just that.
    private func saveEdits() async -> Bool {
        guard let export = session.environment.registry.command("project.export") else { return await session.save(asset.id) }
        return await session.saveEdits(for: export, ["assets": [.string(asset.id)]])
    }
}
