import Testing
@testable import GTCore

@Test func jsonKeepsIntegersAndOrder() throws {
    let v: JSONValue = ["b": 1, "a": 1.5]
    #expect(String(decoding: try v.data(), as: UTF8.self) == #"{"a":1.5,"b":1}"#)
}
