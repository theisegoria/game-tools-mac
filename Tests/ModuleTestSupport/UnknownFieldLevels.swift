import Foundation
import GTCore
import Testing

// Compiled into the tests of every module whose files can hold fields of a newer version of the tool.

/// Checks that a stored project loses nothing when it is saved again, and that a field this version doesn't know is found on every level.
/// `saved` reads a project as the tool does and encodes it again. Returns the levels, such as `values` or `clips[].origin`.
@discardableResult
func checkUnknownFields(in file: Data, _ name: String, saved: (Data) throws -> Data) throws -> Set<String> {
    let reads: (Data) throws -> Void = { _ = try saved($0) }
    #expect(try UnknownFields.paths(in: file, saved: saved(file), reads: reads) == [], "\(name) comes from this version")

    let root = try JSONSerialization.jsonObject(with: file, options: .mutableContainers)
    var levels: [String: (path: String, level: NSMutableDictionary)] = [:]
    func collect(_ value: Any, path: String, kind: String) {
        if let level = value as? NSMutableDictionary {
            levels[kind] = levels[kind] ?? (path, level)
            for key in level.allKeys.compactMap({ $0 as? String }) { collect(level[key]!, path: path.isEmpty ? key : "\(path).\(key)", kind: kind.isEmpty ? key : "\(kind).\(key)") }
        } else if let list = value as? [Any] {
            for (i, value) in list.enumerated() { collect(value, path: "\(path)[\(i)]", kind: "\(kind)[]") }
        }
    }
    collect(root, path: "", kind: "")

    var checked = Set<String>()
    for (kind, (path, level)) in levels {
        level["addedLater"] = ["amount": 0.5]
        defer { level.removeObject(forKey: "addedLater") }
        let newer = try JSONSerialization.data(withJSONObject: root)
        // A list of numbers by name takes no such field. The tool refuses the file, so nothing is lost.
        guard let again = try? saved(newer) else { continue }
        let expected = path.isEmpty ? "addedLater" : "\(path).addedLater"
        #expect(try UnknownFields.paths(in: newer, saved: again, reads: reads) == [expected], "\(name)")
        checked.insert(kind)
    }
    return checked
}

extension JSONValue {
    /// The same with one more field at the top.
    func adding(_ field: String, _ value: JSONValue) -> JSONValue {
        guard case .object(var fields) = self else { return self }
        fields[field] = value
        return .object(fields)
    }
}

/// Every sample file with this ending, in subfolders too.
func samples(in folder: URL, _ fileExtension: String) -> [URL] {
    let names = (try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []
    return names.sorted().filter { $0.hasSuffix(".\(fileExtension)") }.map { folder.appending(path: $0) }
}
