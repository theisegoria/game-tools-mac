import Foundation

// Names only have to be unique within one kind: a project may hold the material Brick beside the neural texture Brick.
// So a command finds its asset by the kinds it takes.

extension ProjectAccess {
    /// The asset that a command means, by id or by name, checked to be of one of `kinds` and to be there.
    ///
    /// A name that several assets have is no problem when only one of them is of these kinds. `others` are kinds that the command takes too:
    /// they are only looked at when nothing of `kinds` has the name. So a project comes before the bake that was named after it.
    /// `next` says what to do about an asset of a kind that the command doesn't take, by that kind.
    public func asset(_ reference: String?, kinds: [String], or others: [String] = [], next: [String: String] = [:]) async throws
        -> (asset: Asset, url: URL, state: AssetState) {
        let reference = reference ?? "", all = await assets()
        let found = all.first { $0.id == reference }.map { [$0] } ?? all.filter { $0.name == reference }
        let fitting = [kinds, others].lazy.map { wanted in found.filter { wanted.contains($0.kind) } }.first { !$0.isEmpty } ?? []
        guard let asset = fitting.first else {
            // The project's own answer to a name that nothing has.
            guard let other = found.first else { _ = try await self.asset(reference); throw CommandError("asset.notFound", "There is no asset called \(reference).") }
            let wanted = (kinds + others).joined(separator: " or ")
            throw CommandError("usage.wrongKind", "\"\(other.name)\" is a \(other.kind). This needs a \(wanted).", next: next[other.kind] ?? "Choose a \(wanted) asset.")
        }
        guard fitting.count == 1 else {
            throw CommandError("asset.ambiguous", "\(fitting.count) assets are called \(reference): \(fitting.map { "\($0.kind) \($0.id)" }.joined(separator: ", ")).", next: "Use the id.")
        }
        let state = try await state(of: asset)
        guard state != .missing else {
            throw CommandError("asset.missing", "The file of \"\(asset.name)\" is missing.", next: "Restore \(asset.path), or make it again.")
        }
        return (asset, url(of: asset), state)
    }

    /// Commands that start a job ask this first, so nobody waits hours for a result that then gets another name.
    public func isTaken(_ name: String, kind: String) async -> Bool {
        await assets().contains { $0.kind == kind && $0.name.lowercased() == name.lowercased() }
    }
}

extension ToolModule {
    /// What a person should know about the state of an asset that a command has used.
    public static func stateWarnings(_ asset: Asset, _ state: AssetState) -> [String] {
        switch state {
        case .changedOutside: ["\"\(asset.name)\" was changed by another program since it was recorded."]
        case .outOfDate: ["\"\(asset.name)\" is out of date: something it was made from has changed."]
        case .current, .missing: []
        }
    }

    /// A project file can link to files beside it, which a copy leaves behind.
    public static func linkedFileWarnings(_ paths: [String]) -> [String] {
        paths.isEmpty ? [] : ["The project links to files beside it, which were not copied: \(paths.joined(separator: ", "))."]
    }

    /// Checks a name that becomes a file or a folder.
    public static func plainName(_ name: String, _ field: String) throws -> String {
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":"), name.utf8.count <= 200 else {
            throw CommandError("usage.badName", "\"\(name)\" cannot be used as a file name.", next: "Pass a plain \(field), without slashes.")
        }
        return name
    }
}
