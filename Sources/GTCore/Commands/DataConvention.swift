import Foundation

/// How the numbers in an exported file are meant. For formats that have no rule of their own, because then nobody else can say it.
///
/// glTF has Y up, meters and green pointing up by its specification, and USD says in the file what it has. Importers turn those by
/// themselves, so an exporter says nothing about them. The convention of everything else goes into the origin file, and project.export
/// warns where the profile asks for something else. The tools have no setting for it, and their formats are never changed.
public struct DataConvention: Sendable, Hashable {
    public var upAxis: EngineProfile.Axis?
    public var units: EngineProfile.Units?
    /// Which way green points in the normal maps.
    public var normalY: EngineProfile.NormalY?

    /// Leave out what the data doesn't have. A track of head turns has an up axis but no lengths.
    public init(upAxis: EngineProfile.Axis? = nil, units: EngineProfile.Units? = nil, normalY: EngineProfile.NormalY? = nil) {
        self.upAxis = upAxis; self.units = units; self.normalY = normalY
    }

    /// What the tools use for everything with positions in it.
    public static let yUpMeters = DataConvention(upAxis: .y, units: .m)

    var facts: [String: String] { ["upAxis": upAxis?.rawValue, "units": units?.rawValue, "normalY": normalY?.rawValue].compactMapValues(\.self) }
    var json: JSONValue { .object(facts.mapValues(JSONValue.string)) }

    /// In the words of the profile's own file, so that nothing has to be translated or guessed.
    func mismatchWarning(_ asset: Asset, _ format: String, _ profile: EngineProfile) -> String? {
        let wanted = DataConvention(upAxis: profile.upAxis, units: profile.units, normalY: profile.normalY).facts
        let wrong = facts.filter { wanted[$0.key] != nil && wanted[$0.key] != $0.value }.keys.sorted()
        guard !wrong.isEmpty else { return nil }
        let has = wrong.map { "\($0) \(facts[$0]!)" }.joined(separator: ", "), asked = wrong.map { "\($0) \(wanted[$0]!)" }.joined(separator: ", ")
        return "\(asset.name): the \(format) export has \(has), but the profile \(profile.name) asks for \(asked). Its origin file says so too."
    }
}
