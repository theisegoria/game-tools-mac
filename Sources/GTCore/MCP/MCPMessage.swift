import Foundation

/// A request's id, as the JSON text that the client sent. Int and Double would change a long number.
struct RequestID: Hashable, Sendable {
    let json: String
    static let null = RequestID(json: "null")
    private init(json: String) { self.json = json }

    /// nil unless `value` is text or a number. `path` leads to it in `line`.
    init?(_ value: JSONValue?, at path: [String], in line: Data) {
        switch value {
        case .string?, .int?, .number?: break
        default: return nil
        }
        guard let value, let plain = try? value.data() else { return nil }
        json = value.stringValue == nil ? Self.number(value, at: path, in: line) ?? String(decoding: plain, as: UTF8.self) : String(decoding: plain, as: UTF8.self)
    }

    /// The number's own text. nil when it is not found, or when another member of the same name counts.
    private static func number(_ value: JSONValue, at path: [String], in line: Data) -> String? {
        let text = line.withUnsafeBytes { bytes -> Data? in
            var walk = JSONWalk(bytes: bytes)
            for key in path { guard walk.enter(key) else { return nil } }
            return Data(bytes[walk.skip()])
        }
        guard let text, (try? JSONDecoder().decode(JSONValue.self, from: text)) == value else { return nil }
        return String(decoding: text, as: UTF8.self)
    }
}

/// Steps through JSON that was already read once without an error. Wrong bytes can only make it stop early.
private struct JSONWalk {
    let bytes: UnsafeRawBufferPointer
    var at = 0

    private var byte: UInt8 { at < bytes.count ? bytes[at] : 0 }
    private var isSpace: Bool { [0x20, 0x09, 0x0A, 0x0D].contains(byte) }
    private mutating func space() { while isSpace { at += 1 } }

    /// Goes to the value of `key` in the object that starts here.
    mutating func enter(_ key: String) -> Bool {
        space()
        guard byte == UInt8(ascii: "{") else { return false }
        at += 1
        while at < bytes.count {
            space()
            guard byte == UInt8(ascii: "\"") else { return false }
            let name = bytes[skip()]
            space()
            guard byte == UInt8(ascii: ":") else { return false }
            at += 1
            space()
            let isKey = name.contains(UInt8(ascii: "\\")) ? (try? JSONDecoder().decode(String.self, from: Data(name))) == key : name.dropFirst().dropLast().elementsEqual(key.utf8)
            if isKey { return true }
            _ = skip()
            space()
            guard byte == UInt8(ascii: ",") else { return false }
            at += 1
        }
        return false
    }

    /// Goes past the value that starts here and returns its place.
    mutating func skip() -> Range<Int> {
        let start = at
        var depth = 0
        repeat {
            switch byte {
            case UInt8(ascii: "\""):
                at += 1
                while at < bytes.count, byte != UInt8(ascii: "\"") { at += byte == UInt8(ascii: "\\") ? 2 : 1 }
                at += 1
            case UInt8(ascii: "["), UInt8(ascii: "{"): depth += 1; at += 1
            case UInt8(ascii: "]"), UInt8(ascii: "}"): depth -= 1; at += 1
            default:
                at += 1
                while depth == 0, at < bytes.count, !isSpace, ![UInt8(ascii: ","), UInt8(ascii: "]"), UInt8(ascii: "}")].contains(byte) { at += 1 }
            }
        } while depth > 0 && at < bytes.count
        at = min(at, bytes.count)
        return min(start, at)..<at
    }
}

/// One message to the client. `body` has `place` where the request's id belongs.
struct MCPMessage: Sendable {
    let body: JSONValue
    let id: RequestID

    /// New in every process, so no text from outside can be the same.
    private static let mark = "id \(UUID().uuidString)"
    static let place = JSONValue.string(mark)

    func data() throws -> Data {
        var data = try body.data()
        let mark = Data("\"\(Self.mark)\"".utf8), text = Data(id.json.utf8)
        var from = data.startIndex
        while let found = data.range(of: mark, in: from..<data.endIndex) {
            data.replaceSubrange(found, with: text)
            from = found.lowerBound + text.count
        }
        return data
    }
}
