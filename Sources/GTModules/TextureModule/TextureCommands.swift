import Foundation
import GTCore
import NeuralTextureKit

extension TextureModule {
    static let roleNames = ChannelRole.allCases.map(\.rawValue)

    // MARK: Scan

    static let scan = Command(
        name: "texture.scan", summary: "Show what training on a material would use, and any problems",
        input: Schema([Field("material", .asset, "The material", required: true, position: 0)]),
        output: Schema([Field("trainable", .bool, "Whether it can be trained"), Field("size", .int, "Width it would train at"),
                        Field("channels", .list, "Each channel, its file and size"), Field("problems", .list, "What is wrong or left out"),
                        Field("presets", .list, "File size for each preset")]),
        effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["material"]?.stringValue, kinds: [materialKind])
        let sources = try sources(in: url)
        let assigned = sources.filter { !$0.claims.isEmpty }
        var problems = sources.filter { $0.claims.isEmpty }.map { "\($0.url.lastPathComponent) has no known channel and is left out" }
        var extents: [(Int, Int)] = [], channels: [JSONValue] = [], blocked = assigned.isEmpty
        if assigned.isEmpty { problems.append("No usable maps were found") }
        if let problem = ChannelSource.problem(in: assigned) { problems.append(problem.localizedDescription); blocked = true }
        for source in assigned {
            let file = source.url.lastPathComponent
            guard let (width, height) = TextureImage.extent(of: source.url) else { problems.append("\(file) cannot be read"); blocked = true; continue }
            extents.append((width, height))
            if width != height { problems.append("\(file) is not square (\(width) × \(height)) and would be stretched") }
            for role in source.roles {
                channels.append(.object(["channel": .string(role.rawValue), "file": .string(file), "width": .int(width), "height": .int(height),
                                         "greenFlipped": .bool(role.components == 3 && source.flipGreen)]))
            }
        }
        if Set(extents.map { max($0.0, $0.1) }).count > 1 { problems.append("The maps have different sizes and would be resized to match") }
        let largest = extents.map { max($0.0, $0.1) }.max() ?? 0
        if largest < NeuralTextureModel.minimumSize { problems.append("The maps must be at least \(NeuralTextureModel.minimumSize) pixels wide"); blocked = true }
        let size = MaterialImporter.trainingSize(for: extents)
        if !blocked, size != largest { problems.append("Training uses \(size) pixels, the power of two below \(largest)") }
        let layout = ChannelLayout(roles: assigned.flatMap(\.roles))
        let presets = blocked ? [] : QualityPreset.allCases.map {
            JSONValue.object(["preset": .string($0.rawValue),
                              "bytes": .int(SizeTarget.payloadBytes(size: size, layout: layout, density: $0.density, hiddenWidth: $0.hiddenWidth))])
        }
        return CommandOutput(.object(["trainable": .bool(!blocked), "size": .int(blocked ? 0 : size), "channels": .array(channels),
                                      "problems": .array(problems.map(JSONValue.string)), "presets": .array(presets)]),
                             warnings: stateWarnings(asset, state))
    }

    static func sources(in folder: URL) throws -> [ChannelSource] {
        do { return try ChannelDetection.scan(folder: folder) } catch {
            throw CommandError("texture.unreadableMaterial", "The material cannot be read: \(error.localizedDescription)", next: "Run material.inspect on it.")
        }
    }

    // MARK: Read

    static let texture = Field("texture", .asset, "The neural texture", required: true, position: 0)

    static let inspect = Command(
        name: "texture.inspect", summary: "Show a neural texture's channels and size",
        input: Schema([texture]),
        output: Schema([Field("asset", .object, "The texture"), Field("state", .string, "Whether its file is current"), Field("facts", .object, "What its file says")]),
        effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["texture"]?.stringValue, kinds: [kindID])
        return CommandOutput(.object(["asset": try JSONValue(encoding: asset), "state": .string(state.rawValue), "facts": facts(try model(at: url))]),
                             warnings: stateWarnings(asset, state))
    }

    static let preview = Command(
        name: "texture.preview", summary: "Make a small picture of one channel, 1024 pixels or less",
        input: Schema([texture, Field("channel", .choice(roleNames), "The channel to show", default: "albedo"),
                       Field("maxPixel", .int, "Longest side in pixels", default: 512, range: 16...1024)]),
        output: Schema([Field("channel", .string, "The channel shown")]), effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["texture"]?.stringValue, kinds: [kindID])
        let role = ChannelRole(rawValue: input["channel"]?.stringValue ?? "albedo") ?? .albedo
        let png = try preview(try model(at: url), role: role, maxPixel: input["maxPixel"]?.intValue ?? 512)
        let outputs = context.dryRun ? [] : [try savePreview(png, label: "\(asset.id)-\(role.rawValue)", project)]
        return CommandOutput(.object(["channel": .string(role.rawValue)]), outputs: outputs, warnings: stateWarnings(asset, state))
    }

    static func savePreview(_ png: Data, label: String, _ project: any ProjectAccess) throws -> OutputFile { try PreviewFiles.save(png, label: label, project) }

    // MARK: Report

    static let report = Command(
        name: "texture.report", summary: "Measure how close a neural texture is to its material",
        input: Schema([texture, Field("material", .asset, "The material to compare with; the one it was trained from if left out")]),
        output: Schema([Field("meanPSNR", .number, "Average quality in dB at full size; higher is closer"), Field("mips", .list, "Quality of every channel at every size"),
                        Field("sameMaterial", .bool, "Whether the material is unchanged since training")]),
        effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["texture"]?.stringValue, kinds: [kindID])
        let source = asset.origin?.sources.first { $0.role == "material" }
        guard let reference = input["material"]?.stringValue ?? source?.asset else {
            throw CommandError("usage.missing", "It is not recorded which material \"\(asset.name)\" came from.", next: "Pass --material <name>.")
        }
        let (material, folder, materialState) = try await project.asset(reference, kinds: [materialKind])
        let model = try model(at: url)
        let target: MaterialTarget
        do { target = try MaterialImporter.makeTarget(name: model.name, sources: sources(in: folder), sizeLimit: model.size) } catch {
            throw CommandError("texture.unreadableMaterial", "The material cannot be read: \(error.localizedDescription)", next: "Run texture.scan on it.")
        }
        guard target.layout == model.layout, target.size == model.size else {
            throw CommandError("texture.mismatch", "\"\(material.name)\" has other channels or another size than \"\(asset.name)\", so they cannot be compared.",
                               next: "Compare with the material it was trained from, or train again.")
        }
        let same = try source.map { try $0.sha256 == FileHash.sha256(of: folder) }
        return CommandOutput(.object(quality(QualityReport.measure(model: model, against: target)).merging([
            "material": .string(material.id), "sameMaterial": same.map(JSONValue.bool) ?? .null,
        ]) { $1 }), warnings: stateWarnings(asset, state) + stateWarnings(material, materialState))
    }

    static func quality(_ report: QualityReport) -> [String: JSONValue] {
        let mips = report.mips.indices.map { mip -> JSONValue in
            .object(["mip": .int(mip), "meanPSNR": .number(report.meanPSNR(mip: mip)), "channels": .array(report.roles.compactMap { role in
                guard let e = report.error(role, mip: mip) else { return nil }
                var row: [String: JSONValue] = ["channel": .string(role.rawValue), "psnr": .number(e.psnr), "meanError": .number(e.meanAbsolute), "maxError": .number(e.maxAbsolute)]
                if let angle = e.angleDegrees { row["angleDegrees"] = .number(angle) }
                return .object(row)
            })])
        }
        return ["meanPSNR": .number(report.meanPSNR()), "mips": .array(mips)]
    }

    // MARK: Decode

    static let decode = Command(
        name: "texture.decode", summary: "Write a neural texture's channels as pictures",
        input: Schema([texture, Field("mip", .int, "Size step: 0 is full size, each step halves it", default: 0, range: 0...9),
                       Field("profile", .string, "Folder inside Exports", default: "decoded"),
                       Field("name", .string, "Name of the export; the texture's name if left out")]),
        output: Schema([Field("folder", .string, "Where it is"), Field("origin", .object, "Tool, sources and licenses")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["texture"]?.stringValue, kinds: [kindID])
        let model = try model(at: url)
        let mip = input["mip"]?.intValue ?? 0
        guard (0..<model.mips).contains(mip) else {
            throw CommandError("usage.outOfRange", "This texture has \(model.mips) size steps.", next: "Pass --mip 0 to \(model.mips - 1).")
        }
        let profile = try plainName(input["profile"]?.stringValue ?? "decoded", "profile")
        let stem = try plainName(input["name"]?.stringValue ?? asset.name, "name")
        let name = "\(stem)-maps-mip\(mip)", note = "\(name).origin.json", folder = "Exports/\(profile)"
        for file in [name, note] where FileManager.default.fileExists(atPath: project.root.appending(path: "\(folder)/\(file)").path) {
            throw CommandError("export.exists", "\(folder)/\(file) already exists. Nothing is ever replaced.", next: "Pass --name with another name.")
        }
        let origin = await originNote(asset, sha256: try FileHash.sha256(of: url), state: state, command: "texture.decode", settings: ["mip": .int(mip)],
                                      rights: await rights(asset, in: project), kinds: ["material": materialKind],
                                      data: ["png": model.layout.roles.contains(where: isNormal) ? DataConvention(normalY: .plus) : nil], in: project)
        let result: JSONValue = .object(["folder": .string("\(folder)/\(name)"), "origin": origin, "size": .int(model.size >> mip)])
        if context.dryRun { return CommandOutput(result, warnings: stateWarnings(asset, state)) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appending(path: name), stagedNote = staging.appending(path: note)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: false)
        try writeMaps(model, mip: mip, stem: stem, to: staged)
        try origin.data(pretty: true).write(to: stagedNote)
        let outputs = try await project.publishExport([(staged, name), (stagedNote, note)], profile: profile)
        return CommandOutput(result, outputs: outputs, warnings: stateWarnings(asset, state))
    }

}
