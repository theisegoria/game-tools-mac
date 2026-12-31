import Foundation
import GTCore
import Testing

/// The part of a tool's project that matters here: fields that are left out when empty or usual, lists, and names as keys.
private struct Sample: Codable {
    struct Lamp: Codable {
        var name: String
        var kind: String?
        var links: [String: Link]?
    }
    struct Link: Codable { var to: Int }
    /// Left out when it has its usual value, as a tool may do.
    struct Look: Codable {
        var gain = 1.0
        init(from decoder: any Decoder) throws {
            gain = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Double.self, forKey: .gain) ?? 1
        }
        enum CodingKeys: CodingKey { case gain }
        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            if gain != 1 { try c.encode(gain, forKey: .gain) }
        }
    }
    var name: String
    var values: [String: Double]
    var lamps: [Lamp]?
    var look: Look?
    var notes: [String: String]?
}

@Suite struct UnknownFieldsTests {
    private func unknown(_ file: String) throws -> [String] {
        let data = Data(file.utf8), read: (Data) throws -> Void = { _ = try JSONDecoder().decode(Sample.self, from: $0) }
        return try UnknownFields.paths(in: data, saved: JSONEncoder().encode(JSONDecoder().decode(Sample.self, from: data)), reads: read)
    }

    @Test func aKnownFieldIsNeverReported() throws {
        #expect(try unknown(#"{"name":"A","values":{}}"#) == [])
        #expect(try unknown(#"{"name":"A","values":{"anything":1},"lamps":null,"notes":{"x":"y"}}"#) == [])
        // The usual value is not written again. Reading shows that the field is known.
        #expect(try unknown(#"{"name":"A","values":{},"lamps":[],"look":{"gain":1},"notes":{}}"#) == [])
        #expect(try unknown(#"{"name":"A","values":{},"lamps":[{"name":"L","kind":null,"links":{"a":{"to":1}}}]}"#) == [])
    }

    @Test func anUnknownFieldIsNamedWithItsPlace() throws {
        #expect(try unknown(#"{"name":"A","values":{},"fog":false}"#) == ["fog"])
        #expect(try unknown(#"{"name":"A","values":{},"fog":{"near":1,"far":2}}"#) == ["fog"])
        #expect(try unknown(#"{"name":"A","values":{},"lamps":[{"name":"L"},{"name":"M","falloff":2}]}"#) == ["lamps[1].falloff"])
        #expect(try unknown(#"{"name":"A","values":{},"lamps":[{"name":"L","links":{"a":{"to":1,"via":[]}}}],"look":{"gain":1,"hue":0}}"#)
            == ["lamps[0].links.a.via", "look.hue"])
        // null says the same as no field.
        #expect(try unknown(#"{"name":"A","values":{},"fog":null}"#) == [])
    }

    @Test func theErrorNamesTheFieldsAndTheTool() throws {
        let file = Data(#"{"name":"A","values":{},"fog":1,"haze":2}"#.utf8), saved = Data(#"{"name":"A","values":{}}"#.utf8)
        let error = #expect(throws: CommandError.self) {
            try UnknownFields.check(file, saved: saved, tool: "Lamp Studio") { _ = try JSONDecoder().decode(Sample.self, from: $0) }
        }
        #expect(error?.code == "asset.newerVersion")
        #expect(error?.message == "A newer version of Lamp Studio wrote this file. This version doesn't know fog, haze and would drop them.")
        try UnknownFields.check(saved, saved: saved, tool: "Lamp Studio") { _ in }
    }
}
