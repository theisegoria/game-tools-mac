import Foundation
import GTCore
import MaterialLabCore
import MaterialLabKit

extension MaterialModule {
    static let export = Command(
        name: "material.export", summary: "Write a material for a game engine or 3D tool",
        input: Schema([Field("material", .asset, "The material", required: true, position: 0),
                       Field("format", .choice(ExportTarget.all.map(\.id)), "What to write", required: true),
                       Field("green", .choice(["up", "down"]), "Which way green points in the normal map, for a game with its own shaders; as the format's engine expects if left out"),
                       Field("profile", .string, "Only the name of the folder inside Exports; the format if left out. An engine profile of that name is not read: green sets the direction of the normals"),
                       Field("name", .string, "Name of the export; the material's name if left out")]),
        output: Schema([Field("format", .string, "The format written"), Field("folder", .string, "Where it is"),
                        Field("origin", .object, "Tool, sources and licenses")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["material"]?.stringValue, kinds: [kindID])
        guard let target = ExportTarget.all.first(where: { $0.id == input["format"]?.stringValue }) else {
            throw CommandError("usage.badChoice", "Unknown format.", next: "Choose one of: \(ExportTarget.all.map(\.id).joined(separator: ", ")).")
        }
        let usual = MaterialNormals.direction(target.id), green = input["green"]?.stringValue.map { $0 == "up" ? EngineProfile.NormalY.plus : .minus }
        guard green == nil || !usual.isFixed else {
            throw CommandError("usage.notUsed", "The \(target.id) format fixes the direction of green by itself.", next: "Leave --green out.")
        }
        let facts = try MaterialFacts(bundle: url)
        let profile = try plainName(input["profile"]?.stringValue ?? target.id, "profile")
        let stem = try plainName(input["name"]?.stringValue ?? asset.name, "name")
        let name = exportName(stem, target)
        let note = "\(name).origin.json"
        let folder = "Exports/\(profile)"
        for file in [name, note] where FileManager.default.fileExists(atPath: project.root.appending(path: "\(folder)/\(file)").path) {
            throw CommandError("export.exists", "\(folder)/\(file) already exists. Nothing is ever replaced.", next: "Pass --name with another name.")
        }
        let made = asset.origin?.settings
        let origin = await originNote(asset, sha256: try FileHash.sha256(of: url), state: state, command: "material.export", settings: .object(["format": .string(target.id), "green": green.map { $0 == .plus ? "up" : "down" }].compactMapValues(\.self)),
                                      rights: rights(asset, facts), about: ["picture": made?["picture"] ?? .null, "pictureSHA256": made?["pictureSHA256"] ?? .null],
                                      data: [target.id: usual.isFixed ? nil : DataConvention(normalY: green ?? usual.green)], in: project)
        let result: JSONValue = .object(["format": .string(target.id), "folder": .string(folder), "origin": origin])
        let warnings = stateWarnings(asset, state) + [MaterialNormals.engineWarning(asset.name, target.id, green)].compactMap(\.self)
        if context.dryRun { return CommandOutput(result, warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: name), stagedNote = staging.appending(path: note)
        try write(url, target.id, green: green, to: staged)
        try origin.data(pretty: true).write(to: stagedNote)
        let outputs = try await project.publishExport([(staged, name), (stagedNote, note)], profile: profile)
        return CommandOutput(result, outputs: outputs, warnings: warnings)
    }

    /// Same naming as Material Lab: Brick.glb, or the folder Brick-unreal.
    static func exportName(_ stem: String, _ target: ExportTarget) -> String {
        target.fileExtension.map { "\(stem).\($0)" } ?? "\(stem)-\(target.id)"
    }

    /// Material Lab's own exporter. `green` turns the normal map of a format that leaves it open.
    static func write(_ bundle: URL, _ format: String, green: EngineProfile.NormalY? = nil, to output: URL) throws {
        var message = [CChar](repeating: 0, count: 512)
        guard PBRLabExportBundle(bundle.path, format, output.path, &message, message.count) != 0 else {
            let why = String(decoding: message.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            throw CommandError("material.exportFailed", "The \(format) export failed: \(why)", next: "Run material.inspect to check the material.")
        }
        let usual = MaterialNormals.direction(format)
        if let green, green != usual.green, !usual.isFixed { try MaterialNormals.turn(in: output) }
    }

    /// Only the person knows the picture's terms. The learned model's weights rule out commercial use.
    static func rights(_ asset: Asset, _ facts: MaterialFacts) -> Rights {
        let settings = asset.origin?.settings
        var rights = Rights(settings, part: "picture") ?? Rights([PartLicense(part: "picture", license: "unknown")])
        if facts.usedLearnedModel || settings?[learnedColor]?.boolValue == true { rights = rights.adding(learnedNormals) }
        return rights
    }
    static let learnedNormals = Rights([PartLicense(part: "learned normals", license: "CC-BY-NC-SA-4.0")], commercialUse: .no)
}

/// For project.export: the same files as material.export writes, with green pointing the way a person chose in the profile,
/// or else the way the format's engine expects.
extension MaterialModule: ExportingModule {
    public static let exporters = [AssetExporter(kind: kindID, formats: ["source"] + ExportTarget.all.map(\.id)) { request in
        let facts = try MaterialFacts(bundle: request.source), rights = rights(request.asset, facts)
        var data: DataConvention?, warnings: [String] = []
        if request.format == "source" {
            try request.copySource()
            // The material's own files are never changed.
            data = DataConvention(normalY: facts.manifest["normal_convention"]?.stringValue?.lowercased() == "-y" ? .minus : .plus)
        } else if let target = ExportTarget.all.first(where: { $0.id == request.format }) {
            try write(request.source, target.id, green: request.profile.normalY, to: request.folder.appending(path: exportName(request.name, target)))
            let usual = MaterialNormals.direction(target.id)
            if !usual.isFixed { data = DataConvention(normalY: request.profile.normalY ?? usual.green) }
            warnings += [MaterialNormals.engineWarning(request.asset.name, target.id, request.profile.normalY)].compactMap(\.self)
        }
        return ExportResult(warnings: warnings, commercialUse: rights.commercialUse, licenses: rights.licenses, data: data)
    }]
}
