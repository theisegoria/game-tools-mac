import Foundation

/// Whose content an asset holds: the license of each part, and whether it may be sold.
///
/// A person says it once, when the asset is made from a file. It stays in the origin's settings through every later change, bake and training.
public struct Rights: Sendable, Hashable {
    public var licenses: [PartLicense]
    public var commercialUse: CommercialUse
    public init(_ licenses: [PartLicense] = [], commercialUse: CommercialUse = .unknown) {
        self.licenses = licenses; self.commercialUse = commercialUse
    }

    /// The optional fields of a command that makes an asset from a file. `what` is "picture" or "mesh".
    public static func fields(_ what: String) -> [Field] {
        [Field("license", .string, "License of the \(what), such as CC0-1.0"),
         Field("commercialUse", .choice(["yes", "no", "unknown"]), "Whether the \(what) may be used commercially")]
    }

    /// What an origin says, or nil when it says nothing. `part` is the name of the content that a single license belongs to.
    public init?(_ settings: JSONValue?, part: String) {
        let licenses = settings?["licenses"]?.arrayValue?.compactMap { l -> PartLicense? in
            guard let part = l["part"]?.stringValue, let license = l["license"]?.stringValue else { return nil }
            return PartLicense(part: part, license: license)
        }
        let one = settings?["license"]?.stringValue, use = settings?["commercialUse"]?.stringValue.flatMap(CommercialUse.init)
        guard licenses != nil || one != nil || use != nil else { return nil }
        self.init(licenses ?? [PartLicense(part: part, license: one ?? "unknown")], commercialUse: use ?? .unknown)
    }

    /// For the settings of a job's input, so that the result knows it even when the source is gone.
    public var settings: [String: JSONValue] {
        ["licenses": Self.list(licenses), "commercialUse": .string(commercialUse.rawValue)]
    }

    private static let names = ["license", "licenses", "commercialUse"]
    /// Only the settings about rights, to take them over from an input or an earlier origin.
    public static func kept(from settings: JSONValue?) -> [String: JSONValue] {
        Dictionary(uniqueKeysWithValues: names.compactMap { name in settings?[name].flatMap { $0 == .null ? nil : (name, $0) } })
    }

    /// Both together: one part that may not be sold decides, and one that nothing is known about leaves the whole unknown.
    public func adding(_ other: Rights) -> Rights {
        let uses = [commercialUse, other.commercialUse]
        return Rights(licenses + other.licenses.filter { !licenses.contains($0) },
                      commercialUse: uses.contains(.no) ? .no : uses.contains(.unknown) ? .unknown : .yes)
    }

    static func list(_ licenses: [PartLicense]) -> JSONValue {
        .array(licenses.map { ["part": .string($0.part), "license": .string($0.license)] })
    }
}

/// The origin file beside everything that is exported: which tool made it, from what, how, and whose content it is.
///
/// It holds no dates and no paths, so the same input always gives the same bytes.
public struct OriginNote: Sendable {
    public var asset: Asset
    /// The hash of the content that was exported.
    public var sha256: String
    public var state: AssetState
    public var tool: ModuleDescriptor?
    public var command: String
    public var settings: JSONValue
    public var rights: Rights
    /// More about the asset, such as the picture that a material came from.
    public var about: [String: JSONValue]
    /// The kind of a source by its role, for a source that the project no longer has.
    public var kinds: [String: String]
    /// Axis, unit and normal direction of the exported data, by format. Only for formats that have no rule of their own.
    public var data: [String: DataConvention]

    public init(_ asset: Asset, sha256: String? = nil, state: AssetState, tool: ModuleDescriptor?, command: String, settings: JSONValue,
                rights: Rights = Rights(), about: [String: JSONValue] = [:], kinds: [String: String] = [:], data: [String: DataConvention] = [:]) {
        self.asset = asset; self.sha256 = sha256 ?? asset.sha256; self.state = state; self.tool = tool; self.command = command
        self.settings = settings; self.rights = rights; self.about = about; self.kinds = kinds; self.data = data
    }

    /// `assets` are the project's, for the names of the sources.
    public func json(in assets: [Asset]) -> JSONValue {
        let sources = (asset.origin?.sources ?? []).map { s -> JSONValue in
            if let from = assets.first(where: { $0.id == s.asset }) { return from.originSource(sha256: s.sha256, ["role": .string(s.role)]) }
            return ["asset": .string(s.asset), "name": .null, "kind": kinds[s.role].map(JSONValue.string) ?? .null, "sha256": .string(s.sha256), "role": .string(s.role)]
        }
        var note: [String: JSONValue] = [
            "format": "gametools.origin", "schemaVersion": 1,
            "tool": ["id": .string(tool?.id ?? asset.tool), "name": .string(tool?.name ?? asset.tool), "version": .string(tool?.toolVersion ?? "unknown"),
                     "license": .string(tool?.license ?? "unknown"), "notes": .array((tool?.licenseNotes ?? []).map(JSONValue.string))],
            "command": .string(command), "settings": settings,
            "state": .string(state.rawValue),
            "madeBy": asset.origin.map { ["command": .string($0.command), "settings": $0.settings] } ?? .null,
            "sources": .array([asset.originSource(sha256: sha256, about)] + sources),
            "licenses": Rights.list(rights.licenses),
            "commercialUse": .string(rights.commercialUse.rawValue),
        ]
        let known = data.filter { !$0.value.facts.isEmpty }
        if !known.isEmpty { note["data"] = .object(known.mapValues(\.json)) }
        return .object(note)
    }
}

extension ToolModule {
    /// The origin file of the tool's own export command.
    public static func originNote(_ asset: Asset, sha256: String, state: AssetState, command: String, settings: JSONValue, rights: Rights = Rights(),
                                  about: [String: JSONValue] = [:], kinds: [String: String] = [:], data: [String: DataConvention?] = [:],
                                  in project: any ProjectAccess) async -> JSONValue {
        OriginNote(asset, sha256: sha256, state: state, tool: descriptor, command: command, settings: settings, rights: rights, about: about, kinds: kinds,
                   data: data.compactMapValues(\.self))
            .json(in: await project.assets())
    }
}
