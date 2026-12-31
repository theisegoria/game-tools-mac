import Foundation
import GTCore

/// What the command line and agents may not do alone.
extension ProjectSession {
    /// What a question showed. A yes is for exactly this.
    struct Shown {
        var assets: [Asset] = []
        /// The step that an undo or redo is about.
        var step: ProjectStep?
        /// The real paths of the files, without links on the way.
        var files: [String] = []
    }

    /// Why a command may not run now. nil when it may, or when the registry decides by itself.
    func refusal(_ name: String, _ caller: Caller, dryRun: Bool, shown: Shown) async -> CommandError? {
        for asset in shown.assets {
            guard let now = try? await store.asset(asset.id), now.id == asset.id else {
                return CommandError("asset.notFound", String(localized: "\(asset.name) is not in the project any more."))
            }
            guard now.name == asset.name, now.sha256 == asset.sha256 else {
                return CommandError("approval.changed", String(localized: "\(asset.name) has changed since you were asked."))
            }
        }
        if let step = shown.step, await self.step(for: name)?.id != step.id {
            return CommandError("approval.changed", String(localized: "The project has changed since you were asked."))
        }
        // Since then a link may have taken a file's place, and would lead to another one.
        for file in shown.files where Self.realPath(file) != file {
            return CommandError("approval.changed", String(localized: "\((file as NSString).lastPathComponent) has changed since you were asked."))
        }
        // The registry refuses agents outright. But any program can call itself the command line, so from there the window asks.
        guard caller == .cli, !dryRun, environment.registry.command(name)?.personOnly == true else { return nil }
        return CommandError("approval.required", "\(name) needs a person's approval.", next: "Do it by hand in the Game Tools app.")
    }

    private static func realPath(_ path: String) -> String? {
        guard let found = realpath(path, nil) else { return nil }
        defer { free(found) }
        return String(cString: found)
    }

    private func step(for name: String) async -> ProjectStep? {
        switch name {
        case "project.undo": await store.history().last { !$0.isUndone }
        case "project.redo": await store.history().first { $0.isUndone }
        default: nil
        }
    }

    /// Asks the person. After a yes it runs as the person's own action, on what the question named.
    /// Throws when it could not run anyway, for example because there is no such asset or job.
    func askPermission(_ name: String, _ input: JSONValue, _ caller: Caller, again: Bool = false) async throws {
        guard let command = environment.registry.command(name) else { return }
        let check = await environment.registry.run(name, input: input, context: CommandContext(caller: caller, project: store, jobs: center, dryRun: true))
        if let error = check.error { throw error }

        var values: [String: JSONValue] = [:]
        if case .object(let given) = input { values = given }
        var shown = Shown(), details: [String] = []
        for field in command.input.fields {
            guard let value = values[field.name] else { continue }
            let label = CommandFormModel.label(field)
            if field.kind == .asset, let text = value.stringValue {
                // The id from here on: by the time of the answer, another asset may have the name.
                let asset = try await store.asset(text)
                values[field.name] = .string(asset.id)
                shown.assets.append(asset)
                let isOnly = await store.assets().filter { $0.name == asset.name }.count == 1
                details.append("\(label): \(asset.name)" + (isOnly ? "" : " (\(model.style(asset.tool).name))"))
            } else if field.name == "job", let id = value.intValue, let job = try? await center.job(id) {
                details.append("\(label): \(id), \(job.request.resultName)")
            } else if case .inputPath = field.kind, let path = value.stringValue {
                let real = Self.realPath(path) ?? path
                values[field.name] = .string(real)
                shown.files.append(real)
                details.append("\(label): \(real)")
            } else if let text = AssetFacts.text(value, key: "") { details.append("\(label): \(text)") }
        }
        if name == "asset.link" {
            details.append(String(localized: "Once allowed, this project may read this file on this Mac at any time, for agents too. Its full path is saved in project.json, so everyone who gets the project can see it."))
        } else if name == "asset.allow" {
            details.append(String(localized: "Once allowed, this project may read this file on this Mac at any time, for agents too."))
        }
        if name == "project.undo" || name == "project.redo" {
            guard let step = await step(for: name) else {
                throw name == "project.undo" ? CommandError("project.nothingToUndo", "There is nothing to undo.") : CommandError("project.nothingToRedo", "There is nothing to redo.")
            }
            shown.step = step
            details.append(String(localized: "Step: \(StepText.menu(step))"))
        }
        let request = OwnerRequest(command: name, input: .object(values), caller: caller)
        guard permissions.insert(request).inserted else { return }   // asked twice
        let summary = tr(command.summary)
        let title = caller == .agent ? String(localized: "An agent asks: \(summary)") : String(localized: "The command line asks: \(summary)")
        var message = (details + [name]).joined(separator: "\n")
        if again { message += "\n\n" + String(localized: "This changed after you were asked, so please look again.") }
        ask(Question(title: title, message: message, choices: [
            .init("allow", String(localized: "Allow")) { [weak self] in
                self?.permissions.remove(request)
                self?.allow(request, shown)
            },
            .init("decline", String(localized: "Decline"), .cancel) { [weak self] in
                self?.permissions.remove(request)
                self?.addEvent(String(localized: "Declined: \(summary)"), command: name, caller: .hand)
            },
        ]))
    }

    private func allow(_ request: OwnerRequest, _ shown: Shown) {
        let act: () async -> Bool = { [weak self] in
            guard let self else { return false }
            let answer = await run(request.command, input: request.input, caller: .hand, dryRun: false, shown: shown)
            guard let error = answer.error else { return true }
            guard error.code == "approval.changed" else { tell(error); return false }
            do { try await askPermission(request.command, request.input, request.caller, again: true) } catch { tell(error) }
            return false
        }
        // Removing asks about unsaved edits, whoever wanted it.
        if request.command == "asset.remove", let id = shown.assets.first?.id { remove(id, by: act) } else { Task { _ = await act() } }
    }
}
