import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The commands every project has: project, asset and job. The registry hands it the other modules,
/// so it can inspect, preview, import and export any kind without knowing a tool.
public enum ProjectModule: ModuleAwareModule {
    /// Text that speaks of files but holds no path. project.init does take a path, but to a new folder outside any
    /// project, which no path kind covers, so only a person may run it.
    static let plainText: Set<String> = ["project.init.folder", "project.export.profile", "project.export.name", "asset.import.name", "asset.import.as", "asset.link.name", "asset.link.as"]

    public static let descriptor = ModuleDescriptor(id: "project", name: "Project", symbol: "folder", accent: 0x8E8E93, toolVersion: "0.1.0")
    public static let assetKinds: [AssetKind] = []

    public static func commands(with modules: [any ToolModule.Type]) -> [Command] {
        let kinds = Kinds(modules)
        return project(kinds) + assets(kinds) + jobs + rebuilding(modules) + [compareCommand(kinds)] + versions(kinds) + VariationCommands.commands(with: modules)
    }

    /// What the modules know, by asset kind.
    struct Kinds: Sendable {
        var kinds: [String: AssetKind] = [:]
        var tools: [String: ModuleDescriptor] = [:]
        var exporters: [AssetExporter] = []
        var captures: [CaptureImporter] = []
        init(_ modules: [any ToolModule.Type]) {
            for m in modules {
                captures += m.captures
                for k in m.assetKinds { kinds[k.id] = k; tools[k.id] = m.descriptor }
                if let e = m as? any ExportingModule.Type { exporters += e.exporters }
            }
        }
        var ids: [String] { kinds.keys.sorted() }
        func capture(_ url: URL) -> CaptureImporter? {
            captures.first { $0.fileExtension.lowercased() == url.pathExtension.lowercased() }
        }
        func forFile(_ url: URL) -> [AssetKind] {
            ids.compactMap { kinds[$0] }.filter { $0.fileExtension.lowercased() == url.pathExtension.lowercased() }
        }
    }

    // MARK: project

    private static func project(_ kinds: Kinds) -> [Command] { [
        Command(name: "project.init", summary: "Make a new project folder",
                input: Schema([Field("folder", .string, "The new folder", required: true, position: 0)]),
                output: Schema([Field("root", .string, "Where the project is")]),
                effect: .write, personOnly: true, needsProject: false) { input, context in
            let url = URL(filePath: input["folder"]?.stringValue ?? "").standardizedFileURL
            if context.dryRun {
                if FileManager.default.fileExists(atPath: url.appending(path: "project.json").path) {
                    throw CommandError("project.exists", "There is already a project at \(url.path).")
                }
                return CommandOutput(["root": .string(url.path)])
            }
            let store = try await ProjectStore.create(at: url)
            let root = store.root.path
            await store.close()
            return CommandOutput(["root": .string(root)])
        },
        Command(name: "project.info", summary: "Describe the open project",
                output: Schema([Field("root", .string, "Where the project is"), Field("assets", .int, "How many assets it has"),
                                Field("kinds", .object, "How many of each kind"), Field("attention", .list, "Assets that are not up to date"),
                                Field("jobs", .int, "Jobs that are not finished")]),
                effect: .read) { _, context in
            let project = try context.requireProject()
            let all = await project.assets()
            var attention: [JSONValue] = []
            for a in all {
                let state = try await stateName(a, project)
                if state != "current" { attention.append(["name": .string(a.name), "id": .string(a.id), "state": .string(state)]) }
            }
            let jobs = try await context.jobs?.jobs().filter { !$0.state.isFinished }.count ?? 0
            return CommandOutput(["root": .string(project.root.path), "assets": .int(all.count),
                                  "kinds": .object(Dictionary(grouping: all, by: \.kind).mapValues { .int($0.count) }),
                                  "attention": .array(attention), "jobs": .int(jobs)])
        },
        Command(name: "project.undo", summary: "Undo the last step in the project", output: Schema([stepField]), effect: .write) { _, context in
            try await step(context, "undo", next: { $0.last { !$0.isUndone } }) { try await $0.undo(by: context.caller) }
        },
        Command(name: "project.redo", summary: "Redo the last undone step", output: Schema([stepField]), effect: .write) { _, context in
            try await step(context, "redo", next: { $0.first { $0.isUndone } }) { try await $0.redo(by: context.caller) }
        },
        exportCommand(kinds),
    ] }

    private static let stepField = Field("step", .string, "The name of the step")

    /// The store itself refuses to undo someone else's step, so nothing can come in between.
    private static func step(_ context: CommandContext, _ word: String, next: ([ProjectStep]) -> ProjectStep?,
                             _ act: (any ProjectAccess) async throws -> String?) async throws -> CommandOutput {
        let project = try context.requireProject(), nothing = CommandError("project.nothingTo\(word.capitalized)", "There is nothing to \(word).")
        if context.dryRun {
            guard let step = next(await project.history()) else { throw nothing }
            return CommandOutput(["step": .string(step.name)], warnings: step.isFree(for: context.caller) ? [] : [needsPerson])
        }
        guard let name = try await act(project) else { throw nothing }
        return CommandOutput(["step": .string(name)])
    }
    private static let needsPerson = "Without --dry-run, this needs a person's approval."

    // MARK: assets

    private static let assetField = Field("asset", .asset, "The asset's name or id", required: true, position: 0)
    private static let assetResult = Schema([
        Field("id", .string, "The asset's id"), Field("name", .string, "Its name"), Field("kind", .string, "Its kind"),
        Field("tool", .string, "The tool that made it"), Field("path", .string, "Its path in the project. The full path of a linked file"),
        Field("sha256", .string, "Its recorded hash"), Field("state", .string, "current, outOfDate, changedOutside, missing or notAllowed"),
        Field("linked", .bool, "The file is outside the project"), Field("allowed", .bool, "The project may read it. False only for a linked file that no person on this Mac has allowed"),
    ])

    private static func assets(_ kinds: Kinds) -> [Command] {
        let kindKind: Field.Kind = kinds.ids.isEmpty ? .string : .choice(kinds.ids)
        return [
        Command(name: "asset.list", summary: "List the assets in the project", input: Schema([Field("kind", kindKind, "Only this kind")]),
                output: Schema([Field("assets", .list, "The assets, by name")]), effect: .read) { input, context in
            let project = try context.requireProject()
            var rows: [JSONValue] = []
            for a in await project.assets().sorted(by: { ($0.name, $0.id) < ($1.name, $1.id) }) where input["kind"].map({ $0 == .string(a.kind) }) ?? true {
                rows.append(.object(try await facts(a, project)))
            }
            return CommandOutput(["assets": .array(rows)])
        },
        Command(name: "asset.inspect", summary: "Show an asset's facts, state and sources", input: Schema([assetField]),
                output: Schema(assetResult.fields + [Field("facts", .object, "What the file holds"), Field("origin", .object, "How it was made")]),
                effect: .read) { input, context in
            let project = try context.requireProject()
            let asset = try await project.asset(input["asset"]?.stringValue ?? "")
            var o = try await facts(asset, project)
            if let origin = asset.origin { o["origin"] = try JSONValue(encoding: origin) }
            var warnings: [String] = []
            if !project.isAllowed(asset) {
                warnings.append("\(asset.name) is a file outside the project, and nobody on this Mac has allowed the project to read it. If the path is right, a person can allow it with asset.allow.")
            } else if o["state"] == "missing" { warnings.append("The file is missing.") }
            else if let kind = kinds.kinds[asset.kind] { o["facts"] = try kind.inspect(project.url(of: asset)) }
            else { warnings.append("No tool here can read the kind \"\(asset.kind)\".") }
            return CommandOutput(.object(o), warnings: warnings)
        },
        Command(name: "asset.preview", summary: "Make a small PNG picture of an asset",
                input: Schema([assetField, Field("maxPixel", .int, "The longest side in pixels", default: 1024, range: 16...1024)]),
                output: Schema([Field("path", .string, "The full path of the PNG file"), Field("width", .int, "Pixels across"), Field("height", .int, "Pixels down")]),
                effect: .read) { input, context in
            let project = try context.requireProject()
            let asset = try await project.asset(input["asset"]?.stringValue ?? "")
            guard try await project.state(of: asset) != .missing else { throw CommandError("asset.missing", "The file of \(asset.name) is missing.") }
            let limit = input["maxPixel"]?.intValue ?? 1024
            guard let kind = kinds.kinds[asset.kind], let data = try kind.preview(project.url(of: asset), limit) else {
                throw CommandError("asset.noPreview", "\(asset.name) has no picture.")
            }
            let picture = try Picture.fit(data, limit: limit)
            var result: [String: JSONValue] = ["width": .int(picture.width), "height": .int(picture.height), "path": .null]
            if context.dryRun { return CommandOutput(.object(result)) }
            let file = try PreviewFiles.save(picture.png, label: "asset", project)
            result["path"] = .string(project.root.appending(path: file.path).path(percentEncoded: false))
            return CommandOutput(.object(result), outputs: [file])
        },
        Command(name: "asset.import", summary: "Copy a tool's own file into the project",
                input: Schema([Field("file", .inputPath, "The file or folder to copy, or a capture from a tool's iPhone app", required: true, position: 0),
                               Field("name", .string, "The asset's name. Otherwise the file's name"),
                               Field("as", kindKind, "The kind of asset. Otherwise taken from the file's extension")]),
                output: assetResult, effect: .write) { input, context in
            let project = try context.requireProject()
            let file = URL(filePath: input["file"]?.stringValue ?? "")
            if let capture = kinds.capture(file) { return try await importCapture(file, capture, kinds, input, context) }
            let kind = try pickKind(file, asked: input["as"]?.stringValue, kinds)
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder), isFolder.boolValue == kind.isFolder else {
                throw CommandError("asset.wrongKind", "\(file.lastPathComponent) must be a \(kind.isFolder ? "folder" : "file") to be a \(kind.id).")
            }
            try refuseLinks(in: file)
            _ = try kind.inspect(file)
            let name = input["name"]?.stringValue ?? file.deletingPathExtension().lastPathComponent
            try checkName(name)
            if context.dryRun { return CommandOutput(["name": .string(name), "kind": .string(kind.id)]) }
            let staged = try await project.stagingFolder().appending(path: file.lastPathComponent)
            do {
                try FileManager.default.copyItem(at: file, to: staged)
                let tool = kinds.tools[kind.id]?.id ?? kind.id
                let asset = try await project.add(staged: staged, name: name, kind: kind.id, tool: tool,
                                                  origin: Origin(command: "asset.import", settings: ["file": .string(file.lastPathComponent)]), caller: context.caller)
                return try await written(asset, project)
            } catch {
                try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
                throw error
            }
        },
        Command(name: "asset.link", summary: "Link a file outside the project instead of copying it",
                input: Schema([Field("file", .inputPath, "The tool's own file or folder. It stays where it is. Its full path is saved in project.json, so everyone who gets the project, for example through Git, can see it", required: true, position: 0),
                               Field("name", .string, "The asset's name. Otherwise the file's name"),
                               Field("as", kindKind, "The kind of asset. Otherwise taken from the file's extension")]),
                output: assetResult, effect: .write, approval: .unlessByHand) { input, context in
            let project = try context.requireProject()
            let file = URL(filePath: input["file"]?.stringValue ?? "")
            let kind = try pickKind(file, asked: input["as"]?.stringValue, kinds)
            _ = try LinkApprovals.check(file, kind, project: ProjectStore.realPath(project.root))
            try refuseLinks(in: file)
            _ = try kind.inspect(file)
            let name = input["name"]?.stringValue ?? file.deletingPathExtension().lastPathComponent
            try checkName(name)
            if context.dryRun { return CommandOutput(["name": .string(name), "kind": .string(kind.id), "path": .string(file.path(percentEncoded: false)), "linked": true]) }
            let asset = try await project.link(file, name: name, kind: kind.id, tool: kinds.tools[kind.id]?.id ?? kind.id,
                                               origin: Origin(command: "asset.link", settings: ["file": .string(file.lastPathComponent)]), caller: context.caller)
            return CommandOutput(.object(try await facts(asset, project)))
        },
        Command(name: "asset.allow", summary: "Let the project read a linked file outside it",
                input: Schema([Field("asset", .asset, "The linked asset. Only a link that came with the project needs this", required: true, position: 0), Field("file", .inputPath, "The file's full path, to make sure it is the one you mean", required: true, position: 1)]),
                output: assetResult, effect: .write, personOnly: true) { input, context in
            let project = try context.requireProject()
            let asset = try await project.asset(input["asset"]?.stringValue ?? ""), file = URL(filePath: input["file"]?.stringValue ?? "")
            let allowed = try await project.allowLink(asset.id, file: file, caller: context.caller, dryRun: context.dryRun), found = try await facts(allowed, project)
            return CommandOutput(.object(found), warnings: found["state"] == "changedOutside" ? ["It is not the same as when it was linked. Look at it, then run asset.accept."] : [])
        },
        Command(name: "asset.rename", summary: "Give an asset another name",
                input: Schema([assetField, Field("name", .string, "The new name", required: true, position: 1)]), output: assetResult, effect: .write) { input, context in
            let project = try context.requireProject()
            let asset = try await project.asset(input["asset"]?.stringValue ?? "")
            let name = input["name"]?.stringValue ?? ""
            try checkName(name)
            if context.dryRun { return CommandOutput(["id": .string(asset.id), "name": .string(name)]) }
            return CommandOutput(.object(try await facts(project.rename(asset.id, to: name, caller: context.caller), project)))
        },
        Command(name: "asset.remove", summary: "Move an asset to the project's removed items", input: Schema([assetField]),
                output: Schema([Field("id", .string, "The asset's id"), Field("name", .string, "Its name")]), effect: .write, approval: .unlessByHand) { input, context in
            let project = try context.requireProject()
            let asset = try await project.asset(input["asset"]?.stringValue ?? "")
            let users = await project.assets().filter { $0.origin?.sources.contains { $0.asset == asset.id } ?? false }.map(\.name).sorted()
            if !context.dryRun { try await project.remove(asset.id, caller: context.caller) }
            return CommandOutput(["id": .string(asset.id), "name": .string(asset.name)],
                                 warnings: users.isEmpty ? [] : ["These were made from it: \(users.joined(separator: ", "))."])
        },
        Command(name: "asset.accept", summary: "Accept a file that another program changed", input: Schema([assetField]), output: assetResult, effect: .write) { input, context in
            let project = try context.requireProject()
            let asset = try await project.asset(input["asset"]?.stringValue ?? "")
            guard try await project.state(of: asset) != .missing else { throw CommandError("asset.missing", "The file of \(asset.name) is missing.") }
            if let kind = kinds.kinds[asset.kind] { _ = try kind.inspect(project.url(of: asset)) }
            if context.dryRun { return CommandOutput(.object(try await facts(asset, project))) }
            return try await written(project.acceptOutsideChange(asset.id, caller: context.caller), project)
        },
    ] }

    /// A capture from a tool's iPhone app: the tool makes one of its assets from it, and only that goes into the project.
    private static func importCapture(_ file: URL, _ capture: CaptureImporter, _ kinds: Kinds, _ input: JSONValue, _ context: CommandContext) async throws -> CommandOutput {
        let project = try context.requireProject()
        guard let kind = kinds.kinds[capture.kind] else { throw CommandError("asset.unknownKind", "No tool here knows \(file.lastPathComponent).") }
        if let asked = input["as"]?.stringValue, asked != kind.id {
            throw CommandError("asset.wrongKind", "\(file.lastPathComponent) is not a \(asked) file.", next: "Leave out --as: this capture becomes a \(kind.id).")
        }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder), isFolder.boolValue == capture.isFolder else {
            throw CommandError("asset.wrongKind", "\(file.lastPathComponent) must be a \(capture.isFolder ? "folder" : "file") to be a capture.")
        }
        try refuseLinks(in: file)
        let name = input["name"]?.stringValue ?? file.deletingPathExtension().lastPathComponent
        try checkName(name)
        // Before the work, which can take a while.
        let path = "\(name).\(kind.fileExtension)"
        if await project.isTaken(name, kind: kind.id) { throw CommandError("asset.exists", "\(path) already exists.", next: "Choose another name.") }

        // A dry run checks everything too, but outside the project.
        let work = context.dryRun ? FileManager.default.temporaryDirectory.appending(path: "gametools-capture-\(UUID().uuidString)", directoryHint: .isDirectory)
            : try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: work) }
        if context.dryRun { try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false) }
        let made: CaptureResult
        do {
            made = try await capture.make(file, name, work)
            _ = try kind.inspect(made.file)
        } catch let error as CommandError { throw error } catch is CancellationError { throw CancellationError() } catch {
            throw CommandError("asset.badCapture", "\(file.lastPathComponent) cannot be used: \(error.localizedDescription)",
                               next: "Send the capture from the iPhone again. If that does not help, make a new one.")
        }
        if context.dryRun { return CommandOutput(["name": .string(name), "kind": .string(kind.id)], warnings: made.warnings) }
        var settings = made.settings
        settings["file"] = .string(file.lastPathComponent)
        settings["capture"] = .string(made.captureID)
        let asset = try await project.add(staged: made.file, name: name, kind: kind.id, tool: kinds.tools[kind.id]?.id ?? kind.id,
                                          origin: Origin(command: "asset.import", settings: .object(settings)), caller: context.caller)
        var output = try await written(asset, project)
        output.warnings = made.warnings
        return output
    }

    private static func pickKind(_ file: URL, asked: String?, _ kinds: Kinds) throws -> AssetKind {
        let fitting = kinds.forFile(file)
        if let asked {
            if let kind = fitting.first(where: { $0.id == asked }) { return kind }
            throw CommandError("asset.wrongKind", "\(file.lastPathComponent) is not a \(asked) file.",
                               next: "To make a \(asked) from another file, use \(asked).import if there is one.")
        }
        switch fitting.count {
        case 1: return fitting[0]
        case 0:
            let known = (kinds.ids.compactMap { kinds.kinds[$0]?.fileExtension } + kinds.captures.map(\.fileExtension)).map { "." + $0 }
            throw CommandError("asset.unknownKind", "No tool here knows \(file.lastPathComponent).",
                               next: "Known files: \(known.joined(separator: ", ")). To make a material from a picture, use material.import.")
        default: throw CommandError("asset.ambiguousKind", "\(file.lastPathComponent) could be: \(fitting.map(\.id).joined(separator: ", ")).", next: "Say which with --as.")
        }
    }

    private static func checkName(_ name: String) throws {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw CommandError("usage.badName", "The name is empty.") }
    }

    /// A link inside an imported folder could bring in files from anywhere.
    private static func refuseLinks(in url: URL) throws {
        let key: Set<URLResourceKey> = [.isSymbolicLinkKey]
        guard let all = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(key)) else { return }
        for case let item as URL in all where try item.resourceValues(forKeys: key).isSymbolicLink == true {
            throw CommandError("asset.hasLinks", "\(url.lastPathComponent) holds a link: \(item.lastPathComponent).", next: "Replace the link with the real file.")
        }
    }

    static func facts(_ asset: Asset, _ project: any ProjectAccess) async throws -> [String: JSONValue] {
        ["id": .string(asset.id), "name": .string(asset.name), "kind": .string(asset.kind), "tool": .string(asset.tool),
         "path": .string(asset.path), "sha256": .string(asset.sha256), "linked": .bool(asset.isLinked), "allowed": .bool(project.isAllowed(asset)),
         "state": .string(try await stateName(asset, project))]
    }

    private static func stateName(_ asset: Asset, _ project: any ProjectAccess) async throws -> String {
        project.isAllowed(asset) ? try await project.state(of: asset).rawValue : "notAllowed"
    }

    /// Reads the file back, so the answer reports what is on disk and not what was asked for.
    private static func written(_ asset: Asset, _ project: any ProjectAccess) async throws -> CommandOutput {
        let file = try outputFile(project.url(of: asset), path: asset.path)
        guard file.sha256 == asset.sha256 else { throw CommandError("asset.readBack", "\(asset.name) was written, but the file on disk is different.") }
        return CommandOutput(.object(try await facts(asset, project)), outputs: [file])
    }

    /// `path` is relative to the project, like every path in `outputs`.
    static func outputFile(_ url: URL, path: String) throws -> OutputFile {
        var size = 0
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        if let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true { size = v.fileSize ?? 0 }
        else if let all = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) {
            for case let item as URL in all { if let v = try? item.resourceValues(forKeys: keys), v.isRegularFile == true { size += v.fileSize ?? 0 } }
        }
        return OutputFile(path: path, size: size, sha256: try FileHash.sha256(of: url))
    }

    // MARK: export

    private static func exportCommand(_ kinds: Kinds) -> Command {
        Command(name: "project.export", summary: "Export assets for a game engine",
                input: Schema([Field("profile", .string, "An engine profile, such as generic or blender, or the name of a file in the project's Profiles folder"),
                               Field("profileFile", .inputPath, "An engine profile file, instead of a name"),
                               Field("assets", .list, "Names or ids. Otherwise every asset the profile has a format for"),
                               Field("name", .string, "The new folder under Exports/<profile>/", default: "Export")]),
                output: Schema([Field("folder", .string, "The new folder"), Field("assets", .list, "What was exported, with formats"),
                                Field("profile", .object, "The profile's name, its hash, and whether it came from the project, the shared folder, Game Tools or a file")]),
                effect: .write) { input, context in
            let project = try context.requireProject()
            let found: EngineProfile.Found
            switch (input["profile"]?.stringValue, input["profileFile"]?.stringValue) {
            case (let name?, nil): found = try EngineProfile.find(name, project: project.root)
            case (nil, let file?): found = try EngineProfile.load(URL(filePath: file))
            default: throw CommandError("usage.missing", "Give one of profile and profileFile.")
            }
            let profile = found.profile
            let name = input["name"]?.stringValue ?? "Export"
            guard EngineProfile.isSafeName(name) else { throw CommandError("usage.badName", "\"\(name)\" cannot be a folder name.") }
            let folder = "Exports/\(profile.name)/\(name)"
            guard !FileManager.default.fileExists(atPath: project.root.appending(path: folder).path) else {
                throw CommandError("export.exists", "\(folder) already exists. Nothing is ever replaced.", next: "Pass --name to use another folder.")
            }

            var chosen: [Asset] = [], warnings: [String] = []
            if let wanted = input["assets"]?.arrayValue {
                for w in wanted {
                    let asset = try await project.asset(w.shortText)
                    guard profile.formats[asset.kind]?.isEmpty == false else { throw CommandError("export.noFormat", "The profile \(profile.name) has no format for \(asset.name) (\(asset.kind)).") }
                    if !chosen.contains(where: { $0.id == asset.id }) { chosen.append(asset) }
                }
            } else {
                let all = await project.assets().sorted { ($0.name, $0.kind, $0.id) < ($1.name, $1.kind, $1.id) }
                chosen = all.filter { profile.formats[$0.kind]?.isEmpty == false }
                let rest = all.filter { profile.formats[$0.kind]?.isEmpty != false }.map { "\($0.name) (\($0.kind))" }
                if !rest.isEmpty { warnings.append("Left out, because \(profile.name) has no format for them: \(rest.joined(separator: ", ")).") }
            }
            guard !chosen.isEmpty else { throw CommandError("export.nothing", "The project has nothing that \(profile.name) wants.") }

            // Check everything before the first file is written.
            var states: [String: AssetState] = [:], places = Set<String>()
            for asset in chosen {
                let state = try await project.state(of: asset)
                states[asset.id] = state
                switch state {
                case .current: break
                case .outOfDate: warnings.append("\(asset.name) is out of date: something it was made from has changed. Its origin file says so.")
                case .changedOutside: throw CommandError("asset.changedOutside", "\(asset.name) was changed by another program.", next: "Run asset.accept first.")
                case .missing: throw CommandError("asset.missing", "The file of \(asset.name) is missing.")
                }
                guard places.insert(ProjectPath.key(profile.folder(for: asset))).inserted else {
                    throw CommandError("export.sameFolder", "Two assets would share the folder \(profile.folder(for: asset)).", next: "Add {kind} to the profile's layout, or rename one.")
                }
                for format in profile.formats[asset.kind] ?? [] where format != "source" && exporter(asset, format, kinds) == nil {
                    let known = ["source"] + kinds.exporters.filter { $0.kind == asset.kind }.flatMap(\.formats).filter { $0 != "source" }
                    throw CommandError("export.noFormat", "\(asset.kind) cannot be exported as \"\(format)\".", next: "Known formats: \(known.joined(separator: ", ")).")
                }
            }
            // `data` is known after the export: axes, unit and normal direction by format, as in the origin files.
            func result(_ data: [String: JSONValue] = [:]) -> JSONValue {
                let list = JSONValue.array(chosen.map {
                    .object(["name": .string($0.name), "kind": .string($0.kind), "folder": .string(profile.folder(for: $0)),
                             "formats": .array((profile.formats[$0.kind] ?? []).map(JSONValue.string)), "data": data[$0.id]].compactMapValues(\.self))
                })
                return ["folder": .string(folder), "assets": list,
                        "profile": ["name": .string(profile.name), "from": .string(found.place), "sha256": .string(found.sha256)]]
            }
            if context.dryRun { return CommandOutput(result(), warnings: warnings) }
            var used: [String: JSONValue] = [:]

            // Everything, origin files included, is written to staging and moved into Exports in one step.
            let staging = try await project.stagingFolder()
            do {
                let staged = staging.appending(path: name)
                let all = await project.assets()
                for asset in chosen {
                    try Task.checkCancellation()
                    let place = staged.appending(path: profile.folder(for: asset))
                    try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
                    var use: CommercialUse?, licenses: [PartLicense] = [], data: [String: DataConvention] = [:]
                    let source = project.url(of: asset)
                    for format in profile.formats[asset.kind] ?? [] {
                        let request = ExportRequest(asset: asset, source: source, profile: profile, format: format, folder: place, project: project)
                        guard let e = exporter(asset, format, kinds) else { try request.copySource(); use = use ?? .unknown; continue }
                        let r = try await e.export(request)
                        data[format] = r.data
                        warnings += (r.warnings + [r.data?.mismatchWarning(asset, format, profile)].compactMap(\.self)).filter { !warnings.contains($0) }
                        licenses += r.licenses.filter { !licenses.contains($0) }
                        use = use == nil || use == r.commercialUse ? r.commercialUse : (use == .no || r.commercialUse == .no ? .no : .unknown)
                    }
                    // The files must come from the content that the origin file names.
                    guard try await project.asset(asset.id) == asset, try await project.state(of: asset) == states[asset.id] else {
                        throw CommandError("export.changed", "\(asset.name) changed during the export. Nothing was exported.", next: "Export again.")
                    }
                    let note = originNote(asset, state: states[asset.id] ?? .current, tool: kinds.tools[asset.kind], found: found, rights: Rights(licenses, commercialUse: use ?? .unknown), data: data, all: all)
                    try note.data(pretty: true).write(to: place.appending(path: "origin.json"), options: .withoutOverwriting)
                    used[asset.id] = note["data"]
                }
                let files = try await project.publishExport(staged: staged, profile: profile.name, name: name)
                return CommandOutput(result(used), outputs: files, warnings: warnings)
            } catch {
                try? FileManager.default.removeItem(at: staging)
                throw error
            }
        }
    }

    private static func exporter(_ asset: Asset, _ format: String, _ kinds: Kinds) -> AssetExporter? {
        kinds.exporters.first { $0.kind == asset.kind && $0.formats.contains(format) }
    }

    /// Where an exported asset came from, in the same form as beside the tools' own exports.
    private static func originNote(_ asset: Asset, state: AssetState, tool: ModuleDescriptor?, found: EngineProfile.Found, rights: Rights,
                                   data: [String: DataConvention], all: [Asset]) -> JSONValue {
        let profile = found.profile
        return OriginNote(asset, state: state, tool: tool, command: "project.export", settings: [
            "profile": .string(profile.name), "profileSHA256": .string(found.sha256), "upAxis": .string(profile.upAxis.rawValue),
            "units": .string(profile.units.rawValue), "normalY": profile.normalY.map { .string($0.rawValue) } ?? .null,
            "formats": .array((profile.formats[asset.kind] ?? []).map(JSONValue.string)),
        ], rights: rights, data: data).json(in: all)
    }

    // MARK: jobs

    private static let jobField = Field("job", .int, "The job's number", required: true, position: 0, range: 1...1e9)
    private static let jobResult = Schema([
        Field("id", .int, "The job's number"), Field("command", .string, "What it runs"), Field("state", .string, "Such as waitingForApproval, running or done"),
        Field("progress", .number, "0 to 1"), Field("message", .string, "What it is doing"), Field("metrics", .object, "Its latest numbers"),
        Field("asset", .string, "The id of the asset it added"), Field("error", .object, "Why it failed"), Field("log", .string, "Its log, in the project"),
        Field("timeLimit", .number, "Seconds until it is stopped"), Field("diskEstimate", .int, "Bytes it may need"),
    ])

    private static let jobs: [Command] = [
        Command(name: "job.list", summary: "List the project's jobs", input: Schema([Field("active", .bool, "Leave out finished jobs", default: false)]),
                output: Schema([Field("jobs", .list, "The jobs, newest first")]), effect: .read) { input, context in
            let active = input["active"]?.boolValue ?? false
            let all = try await context.requireJobs().jobs().filter { !active || !$0.state.isFinished }.sorted { $0.id > $1.id }
            return CommandOutput(["jobs": .array(try all.map(row))])
        },
        Command(name: "job.status", summary: "Show how a job is doing", input: Schema([jobField]), output: jobResult, effect: .read) { input, context in
            let job = try await context.requireJobs().job(number(input))
            return CommandOutput(try row(job), job: job.id)
        },
        Command(name: "job.result", summary: "Show what a finished job made", input: Schema([jobField]),
                output: Schema(jobResult.fields + [Field("made", .object, "The asset it added")]), effect: .read) { input, context in
            let job = try await context.requireJobs().job(number(input))
            guard job.state.isFinished else {
                throw CommandError("job.notFinished", "Job \(job.id) is not finished: \(words(job.state)).", next: "Ask again later with job.status.", log: job.log)
            }
            if job.state != .done { throw job.error ?? CommandError("job.\(job.state.rawValue)", "Job \(job.id) was \(words(job.state)).", log: job.log) }
            // What the run itself had to say, such as a file it could not write.
            var output = CommandOutput(try row(job), job: job.id, warnings: job.metrics["result"]?["warnings"]?.arrayValue?.compactMap(\.stringValue) ?? [])
            guard let id = job.asset else { output.warnings.append("Its result is not in the project yet."); return output }
            let project = try context.requireProject()
            // It may have been removed since.
            guard let asset = await project.assets().first(where: { $0.id == id }) else { output.warnings.append("Its asset was removed."); return output }
            let state = try await project.state(of: asset)
            if case .object(var o) = output.result { o["made"] = .object(try await facts(asset, project)); output.result = .object(o) }
            if state != .missing { output.outputs = [try outputFile(project.url(of: asset), path: asset.path)] }
            return output
        },
        Command(name: "job.cancel", summary: "Stop a job", input: Schema([jobField]), output: jobResult, effect: .write) { input, context in
            let jobs = try context.requireJobs(), now = try await jobs.job(number(input))
            // Stopping can throw away hours of work, so another caller's job needs a person. One that only waits for a yes has done nothing yet.
            let asks = context.caller != .hand && context.caller != now.request.caller && !now.state.isFinished && now.state != .waitingForApproval
            if context.dryRun {
                return CommandOutput(try row(now), job: now.id, warnings: asks ? ["Without --dry-run, this needs a person's approval."] : [])
            }
            guard !asks else {
                throw CommandError("approval.required", "Someone else started job \(now.id), so stopping it needs a person's approval.",
                                   next: "Stop it by hand in the Game Tools app.")
            }
            let job = try await jobs.cancel(now.id)
            return CommandOutput(try row(job), job: job.id)
        },
        Command(name: "job.approve", summary: "Let a waiting job start", input: Schema([jobField]), output: jobResult, effect: .write, personOnly: true) { input, context in
            guard context.caller != .agent else { throw CommandError("approval.personOnly", "Only a person may approve a job.") }
            let jobs = try context.requireJobs()
            let job = try await context.dryRun ? jobs.job(number(input)) : jobs.approve(number(input))
            return CommandOutput(try row(job), job: job.id)
        },
    ]

    private static func number(_ input: JSONValue) -> Int { input["job"]?.intValue ?? 0 }

    private static func row(_ j: JobStatus) throws -> JSONValue {
        ["id": .int(j.id), "command": .string(j.request.command), "state": .string(j.state.rawValue), "progress": .number(j.progress),
         "message": .string(j.message), "metrics": j.metrics, "asset": j.asset.map(JSONValue.string) ?? .null,
         "error": try j.error.map { try JSONValue(encoding: $0) } ?? .null, "log": .string(j.log),
         "timeLimit": .number(j.request.timeLimit), "diskEstimate": .int(j.request.diskEstimate)]
    }

    static func words(_ state: JobState) -> String { state == .waitingForApproval ? "waiting for approval" : state.rawValue }
}

/// A PNG that is never larger than asked for.
struct Picture {
    let png: Data, width: Int, height: Int

    static func fit(_ data: Data, limit: Int) throws -> Picture {
        let bad = CommandError("asset.badPreview", "The tool's picture could not be read.")
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int else { throw bad }
        if max(w, h) <= limit, CGImageSourceGetType(source) as String? == UTType.png.identifier { return Picture(png: data, width: w, height: h) }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: min(limit, max(w, h))] as CFDictionary
        let out = NSMutableData()
        guard let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
              let to = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { throw bad }
        CGImageDestinationAddImage(to, small, nil)
        guard CGImageDestinationFinalize(to) else { throw bad }
        return Picture(png: out as Data, width: small.width, height: small.height)
    }
}
