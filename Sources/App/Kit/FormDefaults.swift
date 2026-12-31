import Foundation
import GTCore
import MaterialModule

/// What a person chose in Settings, to fill in the app's forms. Commands never read it, so the command line, agents and
/// everything the app runs without a form give the same result on every Mac. It approves nothing.
struct FormDefaults {
    enum Key {
        static let engine = "defaultEngineProfile", minutes = "defaultGPUMinutes"
        static let materialPreset = "defaultMaterialPreset", green = "defaultMaterialGreen", advanced = "opensAdvancedMaterialControls"
        /// The studios' own views read these two. Inside Game Tools they come from its defaults, not from those of the separate apps.
        static let hints = "hints", metrics = "metrics"
    }
    var store = UserDefaults.standard

    /// The fields to fill in. A stored value that the field doesn't take is ignored.
    func values(for command: Command) -> [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        for field in command.input.fields {
            switch (command.name, field.name) {
            case ("project.export", "profile"): values[field.name] = word(Key.engine)
            case ("material.import", "preset"): values[field.name] = word(Key.materialPreset, for: field)
            case ("material.export", "green"): values[field.name] = word(Key.green, for: field)
            case (_, "minutes"):
                guard case .job(.gpu) = command.effect else { continue }
                let minutes = store.double(forKey: Key.minutes)
                if minutes > 0, field.range?.contains(minutes) != false { values[field.name] = Int(exactly: minutes).map(JSONValue.int) ?? .number(minutes) }
            default: continue
            }
        }
        return values
    }

    private func word(_ key: String, for field: Field? = nil) -> JSONValue? {
        guard let word = store.string(forKey: key), !word.isEmpty else { return nil }
        if case .choice(let all)? = field?.kind, !all.contains(word) { return nil }
        return .string(word)
    }

    /// Another field that can rule out a filled-in value, and when it does. The command would refuse both together.
    static func rival(of field: String, in command: Command) -> (field: String, rulesOut: (String) -> Bool)? {
        switch (command.name, field) {
        case ("project.export", "profile"): ("profileFile", { !$0.isEmpty })
        case ("material.export", "green"): ("format", MaterialModule.fixesGreen)
        default: nil
        }
    }
}
