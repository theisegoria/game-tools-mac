import Foundation

extension Schema {
    /// The same fields as a JSON Schema object, for MCP. Every list that a command takes holds names, and some clients refuse a list without `items`.
    public var jsonSchema: JSONValue { schema(items: ["type": "string"]) }
    /// For results, whose lists hold names, numbers or objects.
    var resultSchema: JSONValue { schema(items: [:]) }

    private func schema(items: JSONValue) -> JSONValue {
        var properties: [String: JSONValue] = [:]
        for field in fields { properties[field.name] = field.jsonSchema(items: items) }
        var o: [String: JSONValue] = ["type": "object", "properties": .object(properties), "additionalProperties": false]
        let required = fields.filter(\.required).map { JSONValue.string($0.name) }
        if !required.isEmpty { o["required"] = .array(required) }
        return .object(o)
    }
}

extension Field {
    func jsonSchema(items: JSONValue) -> JSONValue {
        var o: [String: JSONValue] = ["description": .string(summary)]
        switch kind {
        case .string, .asset: o["type"] = "string"
        case .inputPath: o["type"] = "string"; o["description"] = .string(summary + " (absolute path of an existing file or folder)")
        case .outputPath: o["type"] = "string"; o["description"] = .string(summary + " (new path inside the project)")
        case .int: o["type"] = "integer"
        case .number: o["type"] = "number"
        case .bool: o["type"] = "boolean"
        case .choice(let values): o["type"] = "string"; o["enum"] = .array(values.map(JSONValue.string))
        case .list: o["type"] = "array"; o["items"] = items
        case .object: o["type"] = "object"
        }
        if let defaultValue { o["default"] = defaultValue }
        if let range {
            if range.lowerBound.isFinite { o["minimum"] = Self.limit(range.lowerBound) }
            if range.upperBound.isFinite { o["maximum"] = Self.limit(range.upperBound) }
        }
        return .object(o)
    }

    /// The kind in words, for help, the document and error messages.
    public var kindName: String {
        switch kind {
        case .string: "text"
        case .int: "whole number"
        case .number: "number"
        case .bool: "yes or no"
        case .inputPath: "existing path"
        case .outputPath: "new path in the project"
        case .asset: "asset"
        case .choice(let values): values.joined(separator: ", ")
        case .list: "list"
        case .object: "JSON object"
        }
    }

    static func limit(_ v: Double) -> JSONValue { Int(exactly: v).map(JSONValue.int) ?? .number(v) }
    /// "1 to 1024", or nil without limits.
    var rangeText: String? {
        guard let range else { return nil }
        let low = range.lowerBound.isFinite ? Self.limit(range.lowerBound).shortText : nil
        let high = range.upperBound.isFinite ? Self.limit(range.upperBound).shortText : nil
        switch (low, high) {
        case (let l?, let h?): return "\(l) to \(h)"
        case (let l?, nil): return "\(l) or more"
        case (nil, let h?): return "\(h) or less"
        default: return nil
        }
    }
}

extension JSONValue {
    /// Text without quotes; anything else as compact JSON.
    var shortText: String {
        if case .string(let s) = self { return s }
        return (try? String(decoding: data(), as: UTF8.self)) ?? "?"
    }
}
