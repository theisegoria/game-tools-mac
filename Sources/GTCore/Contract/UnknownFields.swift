import Foundation

/// Fields in a tool's file that this version of the tool doesn't know. A newer version wrote them, and saving the project again would drop them.
///
/// The tools check only the version number of a file, and optional fields join their formats without a new number.
public enum UnknownFields {
    /// The unknown fields of `file` as paths, for example `lights[2].falloff`.
    ///
    /// - Parameters:
    ///   - file: The project as it is stored, `history.current` in the tools with an undo history.
    ///   - saved: The same project, read and encoded again.
    ///   - reads: Reads a project as the tool does and throws if it can't.
    ///
    /// A known field can be missing in `saved` as well, because it is empty or has its usual value. So each missing field is tried:
    /// with a value of a kind that no field has, reading fails for a field that the tool knows and works for one that it ignores.
    public static func paths(in file: Data, saved: Data, reads: (Data) throws -> Void) throws -> [String] {
        if file == saved { return [] }
        let options: JSONSerialization.ReadingOptions = [.fragmentsAllowed, .mutableContainers]
        let stored = try JSONSerialization.jsonObject(with: file, options: options)
        var found: [String] = []
        for place in missing(in: stored, saved: try JSONSerialization.jsonObject(with: saved, options: .fragmentsAllowed)) {
            guard let (holder, key) = place.holder(in: stored) else { continue }
            let value = holder[key]
            holder[key] = probe
            defer { holder[key] = value }
            if (try? reads(JSONSerialization.data(withJSONObject: stored))) != nil { found.append(place.path) }
        }
        return found.sorted()
    }

    /// Refuses a change to a file with unknown fields, before anything is lost.
    public static func check(_ file: Data, saved: Data, tool: String, reads: (Data) throws -> Void) throws {
        let fields = try paths(in: file, saved: saved, reads: reads)
        guard !fields.isEmpty else { return }
        let named = fields.prefix(8).joined(separator: ", ") + (fields.count > 8 ? " and \(fields.count - 8) more" : "")
        throw CommandError("asset.newerVersion", "A newer version of \(tool) wrote this file. This version doesn't know \(named) and would drop \(fields.count == 1 ? "it" : "them").",
                           next: "Change the file with the newer version of \(tool), or update this app.")
    }

    /// No field of any tool reads this, whatever kind it has.
    private static var probe: Any { [[[[[["?": [true]]]]]]] }

    private struct Place {
        var steps: [Step] = []
        enum Step { case key(String), index(Int) }

        func at(_ step: Step) -> Place { Place(steps: steps + [step]) }

        var path: String {
            steps.reduce(into: "") { text, step in
                switch step {
                case .key(let key): text += text.isEmpty ? key : "." + key
                case .index(let i): text += "[\(i)]"
                }
            }
        }

        /// The object that holds the last step's field.
        func holder(in root: Any) -> (NSMutableDictionary, String)? {
            guard case .key(let last)? = steps.last else { return nil }
            var value = root
            for step in steps.dropLast() {
                switch step {
                case .key(let key): guard let next = (value as? NSDictionary)?[key] else { return nil }; value = next
                case .index(let i): guard let list = value as? NSArray, i < list.count else { return nil }; value = list[i]
                }
            }
            return (value as? NSMutableDictionary).map { ($0, last) }
        }
    }

    /// Fields with a value that `saved` has no field for. The deeper levels of such a field aren't listed.
    private static func missing(in stored: Any, saved: Any, at place: Place = Place()) -> [Place] {
        if let stored = stored as? [String: Any] {
            let saved = saved as? [String: Any] ?? [:]
            return stored.flatMap { key, value -> [Place] in
                if value is NSNull { return [] }
                guard let kept = saved[key] else { return [place.at(.key(key))] }
                return missing(in: value, saved: kept, at: place.at(.key(key)))
            }
        }
        if let stored = stored as? [Any], let saved = saved as? [Any] {
            return zip(stored, saved).enumerated().flatMap { missing(in: $1.0, saved: $1.1, at: place.at(.index($0))) }
        }
        return []
    }
}
