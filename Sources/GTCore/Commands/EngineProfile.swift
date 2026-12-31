import Foundation

/// How one game engine wants its files. A JSON file, so anyone can add one:
/// {"name": "my-engine", "upAxis": "y", "units": "m",
///  "formats": {"material": ["png"], "texture": ["source"]}, "layout": "{kind}/{name}"}
public struct EngineProfile: Codable, Sendable, Hashable {
    public enum Axis: String, Codable, Sendable { case y, z }
    public enum Units: String, Codable, Sendable { case m, cm }
    /// Which way green points in a normal map.
    public enum NormalY: String, Codable, Sendable { case plus = "+y", minus = "-y" }

    /// The folder name under Exports/.
    public let name: String
    public let upAxis: Axis
    public let units: Units
    /// The direction for every normal map that can be turned. Left out: as the engine of each format expects.
    public let normalY: NormalY?
    /// Formats wanted for each asset kind. Kinds that are not listed are left out.
    /// "source" is the asset's own file, unchanged.
    public let formats: [String: [String]]
    /// The folder of each asset, from {kind} and {name}.
    public let layout: String

    public init(name: String, upAxis: Axis, units: Units, normalY: NormalY? = nil, formats: [String: [String]], layout: String = "{kind}/{name}") {
        self.name = name; self.upAxis = upAxis; self.units = units; self.normalY = normalY; self.formats = formats; self.layout = layout
    }

    static func isSafeName(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 64 && !s.hasPrefix(".") && !s.hasPrefix(" ") && !s.hasSuffix(" ") && s.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil || "-_ .".unicodeScalars.contains($0)) }
    }

    /// A profile, where it was found, and the hash of its file, which goes into every origin file.
    struct Found: Sendable {
        let profile: EngineProfile
        let place: String
        let sha256: String
    }

    /// Reads strictly. A misspelled or damaged file is refused, never half used.
    static func load(_ url: URL, place: String = "file") throws -> Found {
        let file = url.lastPathComponent
        func bad(_ why: String) -> CommandError {
            CommandError("profile.invalid", "\(file) is not a valid engine profile: \(why)",
                         next: "It needs name, upAxis (y, z), units (m, cm), formats and layout. normalY (+y, -y) may be left out.")
        }
        guard let data = try? Data(contentsOf: url) else { throw bad("it cannot be read.") }
        guard data.count <= 64 * 1024 else { throw bad("it is larger than 64 KB.") }
        guard case .object(let fields)? = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw bad("it is not a JSON object.") }
        let known: Set = ["name", "upAxis", "units", "normalY", "formats", "layout"]
        if let extra = fields.keys.filter({ !known.contains($0) }).min() { throw bad("it has an unknown field, \"\(extra)\".") }
        if let missing = known.filter({ fields[$0] == nil && $0 != "normalY" }).min() { throw bad("\(missing) is missing.") }
        guard fields["normalY"] != .null, let profile = try? JSONDecoder().decode(EngineProfile.self, from: data) else { throw bad("a field has a value it cannot have.") }
        guard isSafeName(profile.name) else { throw bad("the name \"\(profile.name)\" cannot be a folder name.") }
        for (kind, formats) in profile.formats.sorted(by: { $0.key < $1.key }) {
            guard Set(formats).count == formats.count else { throw bad("\(kind) lists a format twice.") }
        }
        let parts = profile.layout.split(separator: "/", omittingEmptySubsequences: false)
        let plain = profile.layout.replacing("{kind}", with: "").replacing("{name}", with: "")
        guard profile.layout.contains("{name}"), !parts.contains(where: { $0.isEmpty || $0.hasPrefix(".") }),
              !plain.contains(where: { "{}\\:".contains($0) }) else {
            throw bad("the layout \"\(profile.layout)\" must be a relative path made of {name}, {kind} and plain text.")
        }
        return Found(profile: profile, place: place, sha256: FileHash.sha256(data))
    }

    /// Looks in the project's Profiles folder, then in the one shared by all projects, then in the ones that ship with Game Tools.
    static func find(_ name: String, project: URL, shipped: URL? = shippedFolder) throws -> Found {
        guard isSafeName(name) else { throw CommandError("usage.badChoice", "\"\(name)\" is not a profile name.", next: "Use --profileFile for a file.") }
        let places = [("project", project.appending(path: "Profiles")), ("shared", OwnerAddress.defaultStateFolder().appending(path: "Profiles"))]
            + (shipped.map { [("shipped", $0)] } ?? [])
        var known = Set<String>()
        for (place, folder) in places {
            // Listed instead of opened, so the letter case must match on every disk.
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }
            guard names.contains(name) else { known.formUnion(names); continue }
            let found = try load(folder.appending(path: name + ".json"), place: place)
            guard found.profile.name == name else {
                throw CommandError("profile.invalid", "\(name).json calls itself \"\(found.profile.name)\".", next: "Give the file and the name inside it the same name.")
            }
            return found
        }
        let choices = known.sorted().joined(separator: ", ")
        throw CommandError("profile.notFound", "There is no engine profile \"\(name)\".",
                           next: (shipped == nil ? "The profiles that come with Game Tools are missing, so install it again. " : "")
                               + (choices.isEmpty ? "" : "There is: \(choices). ") + "Add Profiles/\(name).json to the project, or pass --profileFile <file>.")
    }

    private final class Anchor {}

    /// The profiles in GTCore's resource bundle: inside the app, or beside the command or the tests.
    /// `Bundle.module` is not used because it stops the whole program when the bundle is missing.
    static let shippedFolder: URL? = shippedFolder(in: {
        let own = Bundle(for: Anchor.self), program = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        return [Bundle.main.resourceURL, own.resourceURL, own.bundleURL.deletingLastPathComponent(), program, program?.appending(path: "../Resources").standardizedFileURL]
            .compactMap(\.self)
    }())

    static func shippedFolder(in places: [URL]) -> URL? {
        for place in places {
            let bundle = place.appending(path: "GTCore_GTCore.bundle")
            for inside in ["Contents/Resources/Profiles", "Profiles"] {
                let folder = bundle.appending(path: inside, directoryHint: .isDirectory)
                if FileManager.default.fileExists(atPath: folder.path) { return folder }
            }
        }
        return nil
    }

    static func safe(_ s: String) -> String {
        let t = s.replacing("/", with: "-").replacing(":", with: "-")
        return t.hasPrefix(".") ? "_" + t.dropFirst() : t
    }

    func folder(for asset: Asset) -> String {
        layout.replacing("{kind}", with: Self.safe(asset.kind)).replacing("{name}", with: Self.safe(asset.name))
    }
}

public enum CommercialUse: String, Codable, Sendable { case yes, no, unknown }

/// One asset and one format to export.
public struct ExportRequest: Sendable {
    public let asset: Asset
    public let source: URL
    public let profile: EngineProfile
    public let format: String
    /// Write new files here. Other formats of the same asset share it, so never replace a file.
    public let folder: URL
    /// To look up what the asset was made from. Exporters only read it.
    public let project: any ProjectAccess

    /// The asset's name as a file name, without an extension.
    public var name: String { EngineProfile.safe(asset.name) }
    /// Writes the "source" format: the asset's own file, unchanged.
    public func copySource() throws {
        try FileManager.default.copyItem(at: source, to: folder.appending(path: source.lastPathComponent))
    }
}

/// The license of one part of an export, such as the picture a material came from.
public struct PartLicense: Sendable, Hashable, Codable {
    public let part: String
    public let license: String
    public init(part: String, license: String) { self.part = part; self.license = license }
}

public struct ExportResult: Sendable {
    public var warnings: [String]
    /// Whether the exported content may be sold. Say unknown unless the tool really knows.
    public var commercialUse: CommercialUse
    public var licenses: [PartLicense]
    /// How the numbers are meant. nil for a format with a rule of its own, such as glTF, and for files that are not data for a game.
    public var data: DataConvention?
    public init(warnings: [String] = [], commercialUse: CommercialUse = .unknown, licenses: [PartLicense] = [], data: DataConvention? = nil) {
        self.warnings = warnings; self.commercialUse = commercialUse; self.licenses = licenses; self.data = data
    }
}

public struct AssetExporter: Sendable {
    public let kind: String
    /// "source" may be one of them, when the tool knows the licenses. Otherwise the file is copied and its terms are unknown.
    public let formats: [String]
    public let export: @Sendable (ExportRequest) async throws -> ExportResult
    public init(kind: String, formats: [String], export: @escaping @Sendable (ExportRequest) async throws -> ExportResult) {
        self.kind = kind; self.formats = formats; self.export = export
    }
}

/// Optional. A module adopts it so that project.export can write its assets for an engine.
public protocol ExportingModule: ToolModule {
    static var exporters: [AssetExporter] { get }
}
