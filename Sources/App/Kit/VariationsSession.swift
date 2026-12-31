import CoreGraphics
import Foundation
import GTCore
import GTShell
import ImageIO
import Observation

/// What the Variations sheet works on: the settings to vary, a picture of each combination, and the ones to keep.
@MainActor @Observable final class VariationsSession: Identifiable {
    /// One setting as the person typed it.
    struct Choice: Equatable {
        var name: String
        var from = "", to = "", steps = 5
        /// For a setting with choices.
        var chosen: Set<String> = []
    }
    enum Picture {
        case waiting, working, done(CGImage), failed(String)
        var image: CGImage? { if case .done(let image) = self { image } else { nil } }
    }
    struct Cell: Identifiable {
        let id: Int
        let values: [String: JSONValue]
        let isOriginal: Bool
        var picture = Picture.waiting
    }

    let asset: ShellAsset
    @ObservationIgnored let session: ProjectSession
    private(set) var settings: [VariationSetting] = []
    var first = Choice(name: "")
    /// nil while only one setting varies.
    var second: Choice?
    /// What the pictures show. The fields may say something else by now.
    private(set) var plan: VariationPlan?
    private(set) var cells: [Cell] = []
    private(set) var problem: String?
    private(set) var isMaking = false
    private(set) var isKeeping = false
    private(set) var selection: Set<Int> = []
    /// Where the arrow keys are.
    var cursor: Int?
    var showsLarge = false
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var closed = false

    /// nil when this asset has no variations.
    init?(asset id: String, session: ProjectSession) {
        guard let asset = session.model.asset(id), session.model.canVary(asset) else { return nil }
        self.asset = asset; self.session = session
    }

    // MARK: Settings

    /// Reads what the asset has now and makes the first pictures.
    func start() async {
        guard settings.isEmpty, !closed else { return }
        // Unsaved edits belong to the original that the person sees.
        if session.hasUnsaved(asset.id), await !session.save(asset.id) {
            problem = String(localized: "Your edits could not be saved, so nothing was started.")
            return
        }
        do {
            let record = try await session.store.asset(asset.id), url = session.store.url(of: record), registry = session.environment.registry
            guard let kind = registry.assetKinds.first(where: { $0.id == record.kind }) else { return }
            let facts = try await Task.detached { try kind.inspect(url) }.value
            settings = Variations.settings(kind: record.kind, facts: facts, commands: registry.commands)
            // A flat material has no relief to make stronger, so the usual first setting would change nothing.
            let isFlat = record.kind == "material" && facts["recipe"]?["preset"]?.stringValue == "flat"
            guard let setting = (isFlat ? self.setting("roughness") : nil) ?? settings.first else { problem = String(localized: "This asset has no settings to vary."); return }
            first = Self.suggestion(setting)
            make()
        } catch { problem = ProjectSession.words(error) }
    }

    func setting(_ name: String) -> VariationSetting? { settings.first { $0.name == name } }

    static func suggestion(_ setting: VariationSetting) -> Choice {
        var choice = Choice(name: setting.name)
        if let range = setting.suggested {
            choice.from = shown(.number(range.lowerBound)); choice.to = shown(.number(range.upperBound))
        } else {
            // The current one and the next few, so that the sheet doesn't start with dozens.
            var some = Array(setting.choices.prefix(5))
            if let now = setting.current?.stringValue, setting.choices.contains(now), !some.contains(now) { some[some.count - 1] = now }
            choice.chosen = Set(some)
        }
        return choice
    }

    /// Another setting starts with its own range.
    func choose(_ name: String?, second isSecond: Bool) {
        let choice = name.flatMap(setting).map(Self.suggestion)
        if !isSecond {
            guard let choice else { return }
            first = choice
            if second?.name == name { second = nil }
        } else {
            second = choice
            // Together at most 25.
            if choice != nil { first.steps = min(first.steps, 5) }
        }
    }

    private func axis(_ choice: Choice) throws -> VariationPlan.Axis {
        guard let setting = setting(choice.name) else { throw CommandError("usage.variationSettings", "Variations need one or two different settings.", next: "Choose other settings.") }
        guard setting.range != nil else { return VariationPlan.Axis(setting, setting.choices.filter(choice.chosen.contains).map(JSONValue.string)) }
        func number(_ text: String) throws -> Double {
            guard let value = CommandFormModel.number(text.trimmingCharacters(in: .whitespaces)) else {
                throw CommandError("usage.wrongType", String(localized: "\(Self.label(setting)) must be a number."))
            }
            return value
        }
        return VariationPlan.Axis(setting, try setting.values(from: number(choice.from), to: number(choice.to), steps: choice.steps))
    }

    /// What the fields say now.
    func planned() throws -> VariationPlan { try VariationPlan(asset: asset.id, axes: [axis(first)] + (second.map { [try axis($0)] } ?? [])) }
    /// How many pictures that would be. nil when the fields can't be used.
    var plannedCount: Int? { (try? planned())?.combinations.count }
    var isStale: Bool { (try? planned()) != plan }

    // MARK: Pictures

    /// Makes the pictures for what the fields say, one after the other. Pictures still on their way are given up.
    func make() {
        guard !closed, !isKeeping else { return }
        do {
            let plan = try planned()
            problem = nil
            self.plan = plan
            cells = plan.combinations.enumerated().map { index, values in
                Cell(id: index, values: values, isOriginal: plan.axes.allSatisfy { axis in values[axis.setting.name].map(axis.setting.isCurrent) ?? false })
            }
            selection = []; cursor = nil; showsLarge = false; isMaking = true
        } catch { problem = ProjectSession.words(error); return }
        let before = work
        before?.cancel()
        work = Task { [weak self] in
            // The tool may take a moment to stop. Two at once would need twice the memory.
            await before?.value
            await self?.makePictures()
        }
    }

    private func makePictures() async {
        guard !Task.isCancelled else { return }
        var folder: URL?
        do {
            let record = try await session.store.asset(asset.id), url = session.store.url(of: record), registry = session.environment.registry
            // In the project's staging area, which the next open empties if this process doesn't get to it.
            let place = try await session.store.stagingFolder()
            folder = place
            for index in cells.indices {
                try Task.checkCancellation()
                cells[index].picture = .working
                let values = cells[index].isOriginal ? [:] : cells[index].values
                do {
                    let image = try await VariationPicture.make(record, file: url, values: values, registry: registry, in: place.appending(path: "\(index)"))
                    try Task.checkCancellation()
                    cells[index].picture = .done(image)
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    cells[index].picture = .failed(ProjectSession.words(error))
                }
            }
        } catch {
            if !Task.isCancelled { problem = ProjectSession.words(error) }
        }
        if let folder { try? FileManager.default.removeItem(at: folder) }
        // A newer run has its own cells.
        if !Task.isCancelled { isMaking = false }
    }

    /// Stops after the picture that is being made. The finished ones stay.
    func stop() {
        work?.cancel()
        isMaking = false
        for index in cells.indices { if case .working = cells[index].picture { cells[index].picture = .waiting } }
    }

    /// Ends the work and waits until its files are gone.
    func close() async {
        closed = true
        stop()
        await work?.value
    }

    // MARK: Choosing

    /// The original is already in the project.
    func toggle(_ id: Int) {
        cursor = id
        guard !isKeeping, cells.indices.contains(id), !cells[id].isOriginal else { return }
        if selection.remove(id) == nil { selection.insert(id) }
    }

    enum Move { case left, right, up, down }
    /// Moves the cursor in a grid with this many columns. It stops at the edges.
    func move(_ way: Move, columns: Int) {
        guard !cells.isEmpty else { return }
        guard let now = cursor else { cursor = 0; return }
        let columns = max(1, columns)
        let next = switch way { case .left: now - 1; case .right: now + 1; case .up: now - columns; case .down: now + columns }
        if cells.indices.contains(next) { cursor = next }
    }

    /// Adds every selected one to the project. The project's log holds one asset in each step, so each is undone by itself.
    /// Returns true when all are added. When one fails, the others that were not added yet stay selected.
    func keep() async -> Bool {
        guard !isKeeping, !selection.isEmpty, let plan else { return false }
        isKeeping = true
        defer { isKeeping = false }
        problem = nil
        let run = work
        stop()
        // Its memory is needed now.
        await run?.value
        for id in selection.sorted() {
            let taken = await session.store.assets().filter { $0.kind == asset.kind }.map(\.name)
            let name = Self.freeName(Self.name(asset.name, cells[id].values, plan), taken: taken)
            let answer = await session.run("asset.vary", input: ["asset": .string(asset.id), "name": .string(name), "settings": .object(cells[id].values)])
            if let error = answer.error { problem = ProjectSession.words(error); return false }
            selection.remove(id)
        }
        return true
    }

    // MARK: Words

    static func label(_ setting: VariationSetting) -> String { tr(setting.label ?? AssetFacts.words(setting.name)) }

    static func shown(_ value: JSONValue) -> String {
        if let number = value.doubleValue { return number.formatted(.number.grouping(.never).precision(.fractionLength(0...4))) }
        return value.stringValue.map { AssetFacts.capital(tr($0)) } ?? ""
    }

    /// "Height strength 0.4, Roughness 0.7", in the order of the settings.
    static func words(_ values: [String: JSONValue], _ plan: VariationPlan) -> String {
        plan.axes.compactMap { axis in values[axis.setting.name].map { "\(label(axis.setting)) \(shown($0))" } }.joined(separator: ", ")
    }

    /// "Brick wall – height strength 0.4". A long name of the original is cut, the values are not.
    static func name(_ asset: String, _ values: [String: JSONValue], _ plan: VariationPlan) -> String {
        let parts = plan.axes.compactMap { axis in
            values[axis.setting.name].map { value in
                // "Relief (m)" without its unit. A name with capitals of its own, such as "AO radius", keeps them.
                var label = label(axis.setting)
                if let unit = label.range(of: " (") { label = String(label[..<unit.lowerBound]) }
                if label.dropFirst().first?.isUppercase != true { label = label.prefix(1).lowercased() + label.dropFirst() }
                return "\(label) \(shown(value))"
            }
        }.joined(separator: ", ")
        let base = asset.count > 40 ? asset.prefix(39).trimmingCharacters(in: .whitespaces) + "…" : asset
        return String("\(base) – \(parts)".map { "/\\:".contains($0) ? "-" : $0 })
    }

    /// `ProjectSession.freeName` counts a number at the end up. Here that number is a value, so the count comes after it.
    static func freeName(_ name: String, taken: [String]) -> String {
        guard taken.contains(where: { $0.lowercased() == name.lowercased() }) else { return name }
        return ProjectSession.freeName(name + " 2", taken: taken)
    }
}

/// The picture of one combination, made from a copy of the asset with the tool's own commands.
enum VariationPicture {
    static let side = 320

    /// `folder` is new. It is gone again when this returns.
    @concurrent static func make(_ asset: Asset, file: URL, values: [String: JSONValue], registry: CommandRegistry, in folder: URL) async throws -> CGImage {
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = try await Variations.copy(asset, file: file, with: values, commands: registry.commands, in: folder)
        let context = CommandContext(caller: .hand, project: copy, jobs: nil)
        func run(_ name: String, _ input: [String: JSONValue]) async throws -> [URL] {
            guard let field = registry.command(name)?.input.fields.first(where: { $0.position == 0 })?.name else { throw noPicture(asset) }
            let answer = await registry.run(name, input: .object(input.merging([field: .string(asset.id)]) { $1 }), context: context)
            if let error = answer.error { throw error }
            try Task.checkCancellation()
            return answer.outputs.map { folder.appending(path: $0.path) }
        }
        var picture: CGImage?
        switch asset.kind {
        case "material":
            var maps: [[UInt8]] = []
            for map in ["albedo", "normal", "roughness", "ao"] {
                guard let url = try await run("material.preview", ["map": .string(map), "maxPixel": .int(side)]).first, let pixels = pixels(url) else { throw noPicture(asset) }
                maps.append(pixels)
            }
            let facts = try registry.assetKinds.first { $0.id == asset.kind }?.inspect(copy.file)
            let recipe = facts?["recipe"]
            let metal = recipe?["assigned_metalness_enabled"]?.boolValue == true ? recipe?["assigned_metalness"]?.doubleValue ?? 0 : 0
            picture = lit(color: maps[0], normal: maps[1], roughness: maps[2], ao: maps[3], metal: Float(metal), greenDown: facts?["normals"]?.stringValue == "-Y")
        case "terrain":
            // A larger one takes much longer and looks the same this small. Imported heights may not allow it, and then it stays large.
            if let size = try registry.assetKinds.first(where: { $0.id == asset.kind })?.inspect(copy.file)["size"]?.intValue, size > 257 {
                _ = try? await run("terrain.set", ["setting": "size", "value": "257"])
                try Task.checkCancellation()
            }
            // The tool's own small picture leaves out erosion. The height map has it.
            guard let maps = try await run("terrain.export", ["format": "maps", "name": "maps"]).first(where: { $0.pathExtension != "json" }) else { throw noPicture(asset) }
            picture = try relief(maps)
        case "haptic":
            guard let samples = try await run("haptic.render", ["format": "s8", "name": "drive"]).first(where: { $0.pathExtension == "s8" }) else { throw noPicture(asset) }
            picture = waveform(try Data(contentsOf: samples))
        default: break
        }
        guard let picture else { throw noPicture(asset) }
        return picture
    }

    private static func noPicture(_ asset: Asset) -> CommandError { CommandError("asset.noPreview", "\(asset.name) has no picture.") }

    // MARK: Drawing

    /// The file as `side` × `side` sRGB pixels.
    private static func pixels(_ url: URL) -> [UInt8]? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        // Maps with one channel or none of color hold numbers, which must not be converted.
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = bytes.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return drawn ? bytes : nil
    }

    private static func image(_ bytes: [UInt8], _ width: Int, _ height: Int, alpha: CGImageAlphaInfo = .noneSkipLast) -> CGImage? {
        guard let data = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue), provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// The material as a flat tile under a low lamp near its upper left corner, so that relief, roughness and metal can be told apart.
    static func lit(color: [UInt8], normal: [UInt8], roughness: [UInt8], ao: [UInt8], metal: Float, greenDown: Bool = false) -> CGImage? {
        let linear = (0...255).map { Float(pow(Double($0) / 255, 2.2)) }
        let screen = (0...1024).map { UInt8((pow(Double($0) / 1024, 1 / 2.2) * 255).rounded()) }
        func unit(_ v: SIMD3<Float>) -> SIMD3<Float> { v / max(1e-6, (v * v).sum().squareRoot()) }
        var out = [UInt8](repeating: 255, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let i = (y * side + x) * 4
                var n = SIMD3(Float(normal[i]), Float(normal[i + 1]), Float(normal[i + 2])) / 127.5 - 1
                if greenDown { n.y = -n.y }
                n = unit(n)
                // The tile is 2 wide, with y up.
                let spot = SIMD3(Float(x) / Float(side) * 2 - 1, 1 - Float(y) / Float(side) * 2, 0)
                let l = unit(SIMD3(-1.1, 1.2, 1.3) - spot), v = unit(SIMD3(0, 0, 3) - spot), h = unit(l + v)
                let nl = max(0, (n * l).sum()), nv = max(0.05, (n * v).sum()), nh = max(0, (n * h).sum()), vh = max(0, (v * h).sum())
                let base = SIMD3(linear[Int(color[i])], linear[Int(color[i + 1])], linear[Int(color[i + 2])])
                let rough = max(0.06, Float(roughness[i]) / 255), a = rough * rough, a2 = a * a
                let d = nh * nh * (a2 - 1) + 1, k = (rough + 1) * (rough + 1) / 8
                let shine = a2 / (.pi * d * d) / (4 * (nl * (1 - k) + k) * (nv * (1 - k) + k))
                let mirror = SIMD3<Float>(repeating: 0.04) * (1 - metal) + base * metal
                let fresnel = mirror + (SIMD3(repeating: 1) - mirror) * pow(1 - vh, 5)
                let around = base * (0.22 * Float(ao[i]) / 255)
                let sum = around + (base * ((1 - metal) / .pi) + fresnel * min(shine, 8)) * nl * 3.4
                for c in 0..<3 { out[i + c] = screen[Int(min(1, max(0, sum[c])) * 1024)] }
            }
        }
        return image(out, side, side)
    }

    /// The land from above with a light from the upper left. Reads the folder that the maps export writes.
    static func relief(_ folder: URL) throws -> CGImage? {
        let manifest = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: folder.appending(path: "manifest.json")))
        let raw = try Data(contentsOf: folder.appending(path: "height.r16"))
        guard let n = manifest["samplesPerSide"]?.intValue, n > 1, raw.count == n * n * 2, let step = manifest["height"]?["metersPerStep"]?.doubleValue else { return nil }
        let heights = raw.withUnsafeBytes { bytes in (0..<n * n).map { Float(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 2, as: UInt16.self))) } }
        let stops: [SIMD3<Float>] = [SIMD3(40, 76, 70), SIMD3(94, 133, 86), SIMD3(169, 167, 104), SIMD3(157, 129, 103), SIMD3(201, 195, 177), SIMD3(247, 247, 241)]
        let shown = min(n, side), scale = Float(step)
        var out = [UInt8](repeating: 255, count: shown * shown * 4)
        for y in 0..<shown {
            for x in 0..<shown {
                let u = x * (n - 1) / (shown - 1), v = y * (n - 1) / (shown - 1)
                let left = max(0, u - 1), right = min(n - 1, u + 1), up = max(0, v - 1), down = min(n - 1, v + 1)
                let dx = (heights[v * n + right] - heights[v * n + left]) * scale / Float(right - left)
                let dy = (heights[down * n + u] - heights[up * n + u]) * scale / Float(down - up)
                let light = max(0, (0.64 + 0.51 * dx + 0.57 * dy) / (1 + dx * dx + dy * dy).squareRoot())
                let ramp = heights[v * n + u] / 65535 * 5, k = min(4, Int(ramp)), part = ramp - Float(k)
                let color = (stops[k] * (1 - part) + stops[k + 1] * part) * (0.5 + 0.7 * light)
                for c in 0..<3 { out[(y * shown + x) * 4 + c] = UInt8(min(255, max(0, color[c]))) }
            }
        }
        return image(out, shown, shown)
    }

    /// Left above right, each on the full scale of the drive, so that a weaker one looks weaker. White on clear: the sheet gives it the tool's color.
    static func waveform(_ samples: Data) -> CGImage? {
        let width = side * 2, height = side * 2, half = height / 2, frames = samples.count / 2
        guard frames > 0 else { return nil }
        let bytes = [UInt8](samples)
        var out = [UInt8](repeating: 0, count: width * height * 4)
        for channel in 0..<2 {
            let middle = channel * half + half / 2
            for x in 0..<width {
                let start = x * frames / width, end = min(frames, max(start + 1, (x + 1) * frames / width))
                var low = 0, high = 0
                for i in start..<end { let v = Int(Int8(bitPattern: bytes[i * 2 + channel])); low = min(low, v); high = max(high, v) }
                let reach = half / 2 - 8
                // One line even when it is silent.
                for y in (middle - high * reach / 128 - 1)...(middle - low * reach / 128 + 1) {
                    let i = (y * width + x) * 4
                    for c in 0..<4 { out[i + c] = 255 }
                }
            }
        }
        return image(out, width, height, alpha: .premultipliedLast)
    }
}
