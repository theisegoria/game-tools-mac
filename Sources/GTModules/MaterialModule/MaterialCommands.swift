import Foundation
import GTCore
import ImageIO
import MaterialLabKit

extension MaterialModule {
    /// Larger maps take longer than a command may.
    static let sizes = 2.0...4096.0

    // MARK: Import

    static let importPicture = Command(
        name: "material.import", summary: "Make a material from a picture",
        input: Schema([Field("picture", .inputPath, "The picture", required: true, position: 0),
                       Field("name", .string, "Name of the new material; the file name if left out"),
                       Field("size", .int, "Width of the maps in pixels; the picture's shorter side up to 1024 if left out", range: sizes)]
                      + RecipeOptions.fields + Rights.fields("picture")),
        output: Schema([Field("asset", .object, "The new material"), Field("size", .int, "Width of the maps"), Field("recipe", .object, "The settings used")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let picture = URL(filePath: input["picture"]?.stringValue ?? "")
        let extent = try pictureExtent(picture)
        let side = min(extent.width, extent.height)
        let size = input["size"]?.intValue ?? min(1024, side)
        let name = try plainName(input["name"]?.stringValue ?? picture.deletingPathExtension().lastPathComponent, "name")
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CommandError("usage.badName", "The name is empty.", next: "Pass --name with some text.")
        }
        var warnings: [String] = []
        var recipe = MaterialEngine.defaultRecipe(for: .flat)
        if let preset = input["preset"]?.stringValue {
            recipe = try RecipeOptions.recipe(preset: preset)
        } else {
            let hint = PresetSuggestion.suggest(names: [name, picture.lastPathComponent]).map { " \"\($0.preset.id)\" may suit it." } ?? ""
            warnings.append("No preset was given, so the surface is flat.\(hint)")
        }
        RecipeOptions.apply(input, to: &recipe)
        if size > side { warnings.append("The picture is only \(side) pixels on its shorter side, so \(size) adds no detail.") }
        if await project.assets().contains(where: { $0.kind == kindID && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            throw CommandError("asset.exists", "There is already a material named \"\(name)\".", next: "Pass --name with another name.")
        }
        let facts: [String: JSONValue] = ["size": .int(size), "recipe": try JSONValue(encoding: recipe)]
        if context.dryRun {
            return CommandOutput(.object(facts.merging(["name": .string(name)]) { $1 }), warnings: warnings)
        }

        let source = MaterialSource(id: "import", url: picture, semanticLabel: name, category: "uncategorized",
                                    origin: .imported, reviewStatus: "reviewed", originalEnvelopeURL: nil)
        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let made = try await make(source, recipe, size: size, in: staging)
        var settings = RecipeOptions.given(in: input)
        settings["picture"] = .string(picture.lastPathComponent)
        settings["pictureSHA256"] = .string(made.sourceSHA256)
        settings["size"] = .int(size)
        settings.merge(Rights.kept(from: input)) { $1 }
        let asset = try await project.add(staged: made.bundle, name: name, kind: kindID, tool: toolID,
                                          origin: Origin(command: "material.import", settings: .object(settings)), caller: context.caller)
        return try written(asset, project, facts, warnings + made.warnings)
    }

    // MARK: Derive again

    /// In the origin's settings: the base colour was evened out before.
    static let evenedOut = "baseColorEvened"
    /// In the origin's settings: shading that the learned model saw was taken out of the base colour, so its license stays with the picture.
    static let learnedColor = "baseColorUsedLearnedModel"

    static let derive = Command(
        name: "material.derive", summary: "Make a material's maps again with another preset or settings",
        input: Schema([Field("material", .asset, "The material", required: true, position: 0)] + RecipeOptions.fields),
        output: Schema([Field("asset", .object, "The changed material"), Field("size", .int, "Width of the maps"), Field("recipe", .object, "The settings used")]),
        effect: .write
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["material"]?.stringValue, kinds: [kindID])
        let given = RecipeOptions.given(in: input)
        guard !given.isEmpty else {
            throw CommandError("usage.nothingToDo", "No preset or setting was given.", next: "Pass --preset, or a setting such as --roughness 0.5.")
        }
        guard state != .changedOutside else {
            throw CommandError("asset.changedOutside", "\"\(asset.name)\" was changed by another program, so it is not replaced.",
                               next: "Accept the outside change first.")
        }
        let facts = try MaterialFacts(bundle: url)
        guard let size = facts.size, sizes.contains(Double(size)) else {
            throw CommandError("material.unsupportedSize", "Only materials up to \(Int(sizes.upperBound)) pixels can be made again here.",
                               next: "Use the Material Lab app for this one.")
        }
        // The stored base colour is the one after evening out. The files say so only until the maps are made again, the origin says it from then on.
        let evened = (facts.manifest["recipe"]?["albedo_equalize"]?.doubleValue ?? 0) > 0 || asset.origin?.settings[evenedOut]?.boolValue == true
        var warnings: [String] = []
        var (source, recipe): (MaterialSource, MaterialRecipe)
        do { (source, recipe) = try MaterialBundle.openMaterialBundle(url) } catch { throw failure(error) }
        if let preset = input["preset"]?.stringValue {
            var next = try RecipeOptions.recipe(preset: preset)
            // Evening out a second time would take away real differences in colour.
            if evened { next.albedoEqualize = 0 }
            // A preset says what the surface is. These say how the picture was made and what is written, as in Material Lab.
            next.authoredAlbedo = recipe.authoredAlbedo
            next.normalYDown = recipe.normalYDown
            next.tileMetres = recipe.tileMetres
            next.tileWrap = recipe.tileWrap
            next.bentNormalEnabled = recipe.bentNormalEnabled
            recipe = next
        }
        if facts.hasAuthoredMaps { warnings.append("Maps that were made by hand or by combining materials are replaced by estimates.") }
        if facts.usedLearnedModel { warnings.append("This material used the learned model. The new maps do not.") }
        RecipeOptions.apply(input, to: &recipe)
        let result: [String: JSONValue] = ["size": .int(size), "recipe": try JSONValue(encoding: recipe)]
        if context.dryRun { return CommandOutput(.object(result.merging(["name": .string(asset.name)]) { $1 }), warnings: warnings) }

        let staging = try await project.stagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let made = try await make(source, recipe, size: size, in: staging)
        // Keep what is known about the picture; replace the earlier recipe settings.
        var settings: [String: JSONValue] = [:]
        if case .object(let old)? = asset.origin?.settings {
            let recipeNames = Set(RecipeOptions.fields.map(\.name))
            settings = old.filter { !recipeNames.contains($0.key) }
        }
        settings.merge(given) { $1 }
        if evened { settings[evenedOut] = true }
        if facts.usedLearnedModel, (facts.manifest["recipe"]?["baked_light_removal"]?.doubleValue ?? 1) > 0 { settings[learnedColor] = true }
        settings["recipe"] = result["recipe"]
        settings["size"] = .int(size)
        let changed = try await project.replace(asset.id, staged: made.bundle,
                                                origin: Origin(command: "material.derive", settings: .object(settings), sources: asset.origin?.sources ?? []),
                                                caller: context.caller)
        return try written(changed, project, result, warnings + made.warnings)
    }

    // MARK: Read

    static let inspect = Command(
        name: "material.inspect", summary: "Show a material's maps, settings and problems",
        input: Schema([Field("material", .asset, "The material", required: true, position: 0)]),
        output: Schema([Field("asset", .object, "The material"), Field("state", .string, "Whether its files are current"), Field("facts", .object, "What its files say")]),
        effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["material"]?.stringValue, kinds: [kindID])
        return CommandOutput(.object(["asset": try JSONValue(encoding: asset), "state": .string(state.rawValue),
                                      "facts": try MaterialFacts(bundle: url).json]), warnings: stateWarnings(asset, state))
    }

    static let preview = Command(
        name: "material.preview", summary: "Make a small picture of one map, 1024 pixels or less",
        input: Schema([Field("material", .asset, "The material", required: true, position: 0),
                       Field("map", .choice(MaterialMapKind.allCases.filter(\.isExported).map(\.exportedName)), "The map to show", default: "albedo"),
                       Field("maxPixel", .int, "Longest side in pixels", default: 512, range: 16...1024)]),
        output: Schema([Field("map", .string, "The map shown")]),
        effect: .read
    ) { input, context in
        let project = try context.requireProject()
        let (asset, url, state) = try await project.asset(input["material"]?.stringValue, kinds: [kindID])
        let map = input["map"]?.stringValue ?? "albedo", side = input["maxPixel"]?.intValue ?? 512
        let png = try MaterialFacts(bundle: url).preview(map: map, maxPixel: side)
        let outputs = context.dryRun ? [] : [try savePreview(png, label: "\(asset.id)-\(map)", project)]
        return CommandOutput(.object(["map": .string(map)]), outputs: outputs, warnings: stateWarnings(asset, state))
    }

    static let presets = Command(
        name: "material.presets", summary: "List the material presets",
        output: Schema([Field("presets", .list, "Each preset's id, title and category")]), effect: .read, needsProject: false
    ) { _, _ in
        let library = LibraryPreset.all.map { JSONValue.object(["id": .string($0.id), "title": .string($0.title), "category": .string($0.category)]) }
        let basic = MaterialPreset.allCases.map {
            JSONValue.object(["id": .string(RecipeOptions.basicName($0)), "title": .string($0.title), "category": "Basic"])
        }
        return CommandOutput(.object(["presets": .array(library + basic)]))
    }

    // MARK: Helpers

    struct Made { let bundle: URL; let sourceSHA256: String; let warnings: [String] }

    /// Runs the engine and writes the folder with the library's own writer.
    static func make(_ source: MaterialSource, _ recipe: MaterialRecipe, size: Int, in folder: URL) async throws -> Made {
        do {
            let material = try await MaterialEngine.derive(source: source, recipe: recipe, size: size)
            return Made(bundle: try MaterialBundle.export(material, into: folder), sourceSHA256: material.sourceSHA256, warnings: material.warnings)
        } catch { throw failure(error) }
    }

    static func failure(_ error: any Error) -> any Error {
        switch error {
        case is CommandError, is CancellationError: error
        case MaterialEngineError.cancelled: CancellationError()
        case MaterialEngineError.unreadableImage: CommandError("usage.notAPicture", error.localizedDescription, next: "Use a PNG, JPEG, HEIC or TIFF picture.")
        default: CommandError("material.failed", error.localizedDescription, next: "Check the picture and free disk space, then try again.")
        }
    }

    static func written(_ asset: Asset, _ project: any ProjectAccess, _ facts: [String: JSONValue], _ warnings: [String]) throws -> CommandOutput {
        let file = try outputFile(project.url(of: asset), path: asset.path)
        guard file.sha256 == asset.sha256 else {
            throw CommandError("material.writeMismatch", "The files of \"\(asset.name)\" do not match what was recorded.", next: "Run material.inspect on it.")
        }
        return CommandOutput(.object(facts.merging(["asset": try JSONValue(encoding: asset)]) { $1 }), outputs: [file], warnings: warnings)
    }

    static func savePreview(_ png: Data, label: String, _ project: any ProjectAccess) throws -> OutputFile { try PreviewFiles.save(png, label: label, project) }

    static func pictureExtent(_ url: URL) throws -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int else {
            throw CommandError("usage.notAPicture", "\(url.lastPathComponent) is not a picture this Mac can read.", next: "Use a PNG, JPEG, HEIC or TIFF picture.")
        }
        guard min(width, height) >= 2 else { throw CommandError("usage.pictureTooSmall", "\(url.lastPathComponent) is too small.", next: "Use a larger picture.") }
        return (width, height)
    }
}
