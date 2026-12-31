import Foundation
import GTCore
import HapticComposerKit

extension HapticModule {
    private static let rulesField = Field("rules", .asset, "The haptic rules", required: true, position: 0)
    private static let contactsField = Field("contacts", .inputPath, "A JSON file of timed contacts to use instead of the stored ones")
    private static let profileField = Field("profile", .string, "Folder inside Exports", default: "haptic")

    // MARK: Create

    static let create = Command(
        name: "haptic.create", summary: "Make haptic rules, or copy in an existing .hapticrules file",
        input: Schema([Field("name", .string, "Name of the new asset", required: true, position: 0),
                       Field("from", .inputPath, "A .hapticrules file to copy, with its history"),
                       Field("contacts", .inputPath, "A JSON file of timed contacts to store in the rules")]),
        output: Schema([Field("asset", .string, "Its id"), Field("facts", .object, "What is in it")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let name = try plainName(input["name"]?.stringValue ?? "", "name")
        guard !FileManager.default.fileExists(atPath: project.root.appending(path: "Assets/\(name).\(Studio.projectExtension)").path) else {
            throw CommandError("asset.exists", "There are already haptic rules named \"\(name)\".", next: "Choose another name.")
        }
        var settings: [String: JSONValue] = [:]
        var data: Data
        let file: RuleFile
        if let path = input["from"]?.stringValue {
            let url = URL(filePath: path)
            guard url.pathExtension.lowercased() == Studio.projectExtension else {
                throw CommandError("usage.wrongFile", "\(url.lastPathComponent) is not a .\(Studio.projectExtension) file.", next: "Pass --contacts for a JSON file.")
            }
            file = try RuleFile(url)
            data = try Data(contentsOf: url)
            settings["from"] = .string(url.lastPathComponent)
        } else {
            var new = Project()
            new.name = name
            file = try RuleFile(new: new)
            data = try file.history.encoded()
        }
        if let path = input["contacts"]?.stringValue {
            let next = try withContacts(URL(filePath: path), in: file.project)
            data = try file.changed(to: next, step: "Import")
            settings["contacts"] = .string(URL(filePath: path).lastPathComponent)
        }
        // Read the exact bytes that will be stored.
        let result = try RuleFile(data: data)
        let warnings = previewWarnings(result.project) + (input["from"]?.stringValue == nil ? [] : linkedFileWarnings(file.history.references.map(\.path)))
        if context.dryRun { return CommandOutput(.object(["facts": facts(result)]), warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: "\(name).\(Studio.projectExtension)")
        try data.write(to: staged, options: .withoutOverwriting)
        let asset = try await project.add(staged: staged, name: name, kind: kindID, tool: toolID,
                                          origin: Origin(command: "haptic.create", settings: .object(settings)), caller: context.caller)
        return CommandOutput(.object(["asset": .string(asset.id), "facts": facts(try RuleFile(project.url(of: asset)))]),
                             outputs: [try readBack(asset, in: project)], warnings: warnings)
    }

    // MARK: Inspect and check

    static let inspect = Command(
        name: "haptic.inspect", summary: "Show the controls, rules, materials and history of haptic rules",
        input: Schema([rulesField]), output: Schema([Field("facts", .object, "What is in it"), Field("state", .string, "Whether the file is current")]), effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["rules"]?.stringValue, kinds: [kindID])
        return CommandOutput(.object(["asset": .string(asset.id), "facts": facts(try RuleFile(url)), "state": .string(state.rawValue)]),
                             warnings: stateWarnings(asset, state))
    }

    static let check = Command(
        name: "haptic.check", summary: "Check that haptic rules open, keep a sound history and render on time",
        input: Schema([rulesField, contactsField]),
        output: Schema([Field("seconds", .number, "Length"), Field("contacts", .int, "Contacts rendered"), Field("voiceSteals", .int, "Contacts cut short by others"),
                        Field("rejected", .int, "Updates lost if everything is queued ahead"), Field("driveSHA256", .string, "Hash of the rendered drive")]),
        effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["rules"]?.stringValue, kinds: [kindID])
        let file = try RuleFile(url)
        let review: TimingReview
        do {
            try file.history.verifyPayloads { _ = try Project.read($0) }
            let rules = try input["contacts"]?.stringValue.map { try withContacts(URL(filePath: $0), in: file.project) } ?? file.project
            review = try TimingReview(project: rules)
        } catch let error as CommandError { throw error } catch {
            throw CommandError("haptic.checkFailed", "\"\(asset.name)\": \(error.localizedDescription)", next: "Run haptic.inspect, then fix it with haptic.set.")
        }
        guard review.matchesSingleFrame else {
            throw CommandError("haptic.checkFailed", "\"\(asset.name)\" renders differently with another block size.", next: "Report this. It is a fault in the renderer.")
        }
        var warnings = stateWarnings(asset, state) + file.history.warnings
        if review.rejected > 0 { warnings.append("A game that queues whole blocks ahead would lose \(review.rejected) updates. Spread the contacts out.") }
        return CommandOutput(.object([
            "seconds": .number(Double(review.renderFrames) / Double(review.sampleRate)), "contacts": .int(review.contactUpdates),
            "stateUpdates": .int(review.stateUpdates), "voiceSteals": .int(review.voiceSteals), "rejected": .int(review.rejected),
            "queuePeak": .int(review.queuePeak), "driveSHA256": .string(review.driveSHA256),
        ]), warnings: warnings)
    }

    // MARK: Set

    static let set = Command(
        name: "haptic.set", summary: "Change one control, rule, material or bench value",
        input: Schema([rulesField,
                       Field("setting", .string, "Such as gain, bench.force, rule.impact.pitch or material.wood.loss", required: true, position: 1),
                       Field("value", .string, "The new value; any clears a rule's material or tag", required: true, position: 2)]),
        output: Schema([Field("before", .string, "The old value"), Field("changed", .bool, "False when it already had this value")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["rules"]?.stringValue, kinds: [kindID])
        guard state != .changedOutside else {
            throw CommandError("asset.changedOutside", "Another program changed \(asset.name).", next: "Accept the change first. Nothing was overwritten.")
        }
        let setting = input["setting"]?.stringValue ?? "", value = input["value"]?.stringValue ?? ""
        let file = try RuleFile(url)
        var next = file.project
        let before = try HapticSettings.apply(setting, value, to: &next)
        let changed = next != file.project
        let result: JSONValue = .object(["asset": .string(asset.id), "setting": .string(setting), "value": .string(value), "before": before, "changed": .bool(changed)])
        let data: Data
        do { data = try file.changed(to: next, step: "Set \(setting)"); _ = try RuleFile(data: data) } catch let error as CommandError where error.code == "asset.newerVersion" { throw error } catch {
            throw CommandError("haptic.invalid", "That would break the rules: \(error.localizedDescription)", next: "Run haptic.inspect to see the current values.")
        }
        let warnings = stateWarnings(asset, state) + previewWarnings(next)
        guard changed, !context.dryRun else { return CommandOutput(result, warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: url.lastPathComponent)
        try data.write(to: staged, options: .withoutOverwriting)
        let origin = Origin(command: "haptic.set", settings: .object(["setting": .string(setting), "value": .string(value)]), sources: asset.origin?.sources ?? [])
        let saved = try await project.replace(asset.id, staged: staged, origin: origin, caller: context.caller)
        return CommandOutput(result, outputs: [try readBack(saved, in: project)], warnings: warnings)
    }

    // MARK: Render and export

    static let render = Command(
        name: "haptic.render", summary: "Write one file a game can load: drive samples, a pattern or trigger feedback",
        input: Schema([rulesField,
                       Field("format", .choice(["s8", "tactilepattern", "tactiletrigger"]), "s8 is signed 8-bit stereo at 3 kHz", default: "s8"),
                       contactsField, profileField, Field("name", .string, "Name of the file; the asset's name if left out")]),
        output: Schema([Field("file", .string, "Where it is"), Field("origin", .object, "Tool, sources and licenses")]),
        effect: .write
    ) { input, context in
        let format = input["format"]?.stringValue ?? "s8"
        if format == "tactiletrigger", input["contacts"]?.stringValue != nil {
            throw CommandError("usage.notUsed", "Trigger feedback does not depend on contacts.", next: "Leave --contacts out, or choose another --format.")
        }
        return try await publish(input, context, command: "haptic.render", format: format)
    }

    static let export = Command(
        name: "haptic.export", summary: "Write a complete Tactile library folder with patterns, drive clips and trigger feedback",
        input: Schema([rulesField, contactsField, profileField, Field("name", .string, "Name of the folder; the asset's name if left out")]),
        output: Schema([Field("file", .string, "Where it is"), Field("origin", .object, "Tool, sources and licenses")]),
        effect: .write
    ) { input, context in try await publish(input, context, command: "haptic.export", format: "tactilelibrary") }

    private static func publish(_ input: JSONValue, _ context: CommandContext, command: String, format: String) async throws -> CommandOutput {
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["rules"]?.stringValue, kinds: [kindID])
        let profile = try plainName(input["profile"]?.stringValue ?? "haptic", "profile")
        let stem = try plainName(input["name"]?.stringValue ?? asset.name, "name")
        let name = stem.lowercased().hasSuffix("." + format) ? stem : "\(stem).\(format)"
        let note = "\(name).origin.json", folder = "Exports/\(profile)"
        for file in [name, note] where FileManager.default.fileExists(atPath: project.root.appending(path: "\(folder)/\(file)").path) {
            throw CommandError("export.exists", "\(folder)/\(file) already exists. Nothing is ever replaced.", next: "Pass --name with another name.")
        }
        // Hash and render the same bytes.
        let hash = try FileHash.sha256(of: url)
        var rules = try RuleFile(url).project
        var settings: [String: JSONValue] = ["format": .string(format)]
        if let path = input["contacts"]?.stringValue {
            let contacts = URL(filePath: path)
            rules = try withContacts(contacts, in: rules)
            settings["contacts"] = .string(contacts.lastPathComponent)
            settings["contactsSHA256"] = .string(try FileHash.sha256(of: contacts))
        }
        let origin = await originNote(asset, sha256: hash, state: state, command: command, settings: .object(settings), in: project)
        let result: JSONValue = .object(["file": .string("\(folder)/\(name)"), "origin": origin])
        let warnings = stateWarnings(asset, state)
        let session = try session(for: rules, asset, format: format)
        if context.dryRun { return CommandOutput(result, warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: name), stagedNote = staging.appending(path: note)
        do { try Engine.export(rules, as: format, to: staged, reusing: session) } catch { throw cannotRender(asset, error) }
        try origin.data(pretty: true).write(to: stagedNote)
        let outputs = try await project.publishExport([(staged, name), (stagedNote, note)], profile: profile)
        return CommandOutput(result, outputs: outputs, warnings: warnings)
    }

    // MARK: Helpers

    /// Checked before anything is written.
    static func session(for rules: Project, _ asset: Asset, format: String) throws -> Engine.Session {
        if format == "tactilepattern", rules.bench.states != nil {
            throw CommandError("haptic.cannotRender", "\"\(asset.name)\" has continuous states, which a pattern cannot hold.", next: "Use --format s8, or haptic.export.")
        }
        do { return try Engine.Session(rules) } catch { throw cannotRender(asset, error) }
    }

    /// The same change the tool's Import Events button makes.
    private static func withContacts(_ url: URL, in project: Project) throws -> Project {
        var next = project
        do {
            next.input = try Data(contentsOf: url)
            next.inputName = url.lastPathComponent
            next.bench.singleEvent = false
            _ = try Engine.Session(next)
        } catch {
            throw CommandError("usage.badContacts", "\(url.lastPathComponent) cannot be used: \(error.localizedDescription)",
                               next: "Give a version 1 JSON file with 1 to 4096 events.")
        }
        return next
    }

    private static func previewWarnings(_ project: Project) -> [String] {
        do { _ = try Engine.Session(project); return [] } catch { return ["The rules are saved but cannot be rendered yet: \(error.localizedDescription)"] }
    }

    static func cannotRender(_ asset: Asset, _ error: any Error) -> CommandError {
        CommandError("haptic.cannotRender", "\"\(asset.name)\" cannot be rendered: \(error.localizedDescription)", next: "Run haptic.check on it.")
    }

    private static func readBack(_ asset: Asset, in project: any ProjectAccess) throws -> OutputFile {
        let url = project.url(of: asset)
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        return OutputFile(path: asset.path, size: size, sha256: try FileHash.sha256(of: url))
    }

}
