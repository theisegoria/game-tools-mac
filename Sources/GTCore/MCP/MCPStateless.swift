import Foundation

/// Protocol 2026-07-28. There is no opening handshake: every request says in `_meta` which version it uses and what the client can do,
/// and nothing is remembered from one request to the next.
/// Specification: https://modelcontextprotocol.io/specification/2026-07-28
extension MCPServer {
    static let statelessVersion = "2026-07-28"
    /// Newest first.
    static let supportedVersions = [statelessVersion, protocolVersion]
    static let versionKey = "io.modelcontextprotocol/protocolVersion"
    static let capabilitiesKey = "io.modelcontextprotocol/clientCapabilities"
    static let subscriptionKey = "io.modelcontextprotocol/subscriptionId"
    /// How long a client may keep the tool list. It never changes while the server runs, but a restart can change it.
    static let keepFor = 300_000

    /// nil when the request belongs to 2025-06-18: it has none of the new fields, or it names the old version.
    func readStateless(_ id: RequestID, _ method: String, _ params: JSONValue?) -> Reply? {
        // `initialize` always means the old version, whatever else it carries.
        guard method != "initialize" else { return nil }
        let meta = params?["_meta"]
        let isNew = [Self.versionKey, Self.capabilitiesKey, "io.modelcontextprotocol/clientInfo"].contains { meta?[$0] != nil }
        guard isNew || method == "server/discover" else { return nil }

        guard let version = meta?[Self.versionKey]?.stringValue else {
            return .now(Self.error(id, -32602, "_meta must hold \(Self.versionKey)"))
        }
        guard Self.supportedVersions.contains(version) else {
            return .now(Self.error(id, -32022, "Unsupported protocol version", data: [
                "supported": .array(Self.supportedVersions.map(JSONValue.string)), "requested": .string(version.clipped())]))
        }
        if version == Self.protocolVersion, method != "server/discover" { return nil }
        guard let abilities = meta?[Self.capabilitiesKey], case .object = abilities else {
            return .now(Self.error(id, -32602, "_meta must hold \(Self.capabilitiesKey), an object"))
        }
        let clientHasTasks = if case .object? = abilities["extensions"]?[Self.tasksExtension] { true } else { false }

        switch method {
        case "server/discover":
            var own: [String: JSONValue] = ["tools": ["listChanged": false]]
            if hasTasks { own["extensions"] = [Self.tasksExtension: [:]] }
            return .now(Self.answer(id, complete([
                "supportedVersions": .array(Self.supportedVersions.map(JSONValue.string)), "capabilities": .object(own),
                "instructions": .string(instructions), "ttlMs": .int(Self.keepFor), "cacheScope": "private"])))
        case "tools/list":
            if let refusal = Self.wrongCursor(id, params) { return .now(refusal) }
            return .now(Self.answer(id, complete(["tools": .array(toolList()), "ttlMs": .int(Self.keepFor), "cacheScope": "private"])))
        case "tools/call":
            return toolCall(id, params, stateless: true) { result in
                if clientHasTasks, let task = await startedTask(result) { return complete(task, type: "task") }
                return complete(result)
            }
        case "subscriptions/listen":
            guard let wanted = params?["notifications"], case .object = wanted else {
                return .now(Self.error(id, -32602, "notifications must be an object"))
            }
            if hasTasks, !clientHasTasks, wanted["taskIds"] != nil { return .now(Self.needsTasks(id)) }
            return .listen(id: id)
        case "tasks/get", "tasks/update", "tasks/cancel":
            guard hasTasks else { break }
            return clientHasTasks ? readTask(id, method, params) : .now(Self.needsTasks(id))
        default: break
        }
        return .now(Self.noMethod(id, method))
    }

    /// Adds what every 2026-07-28 result carries: its type, and which server it came from.
    func complete(_ result: JSONValue, type: String = "complete") -> JSONValue {
        guard case .object(var o) = result else { return result }
        o["resultType"] = .string(type)
        o["_meta"] = ["io.modelcontextprotocol/serverInfo": serverInfo]
        return .object(o)
    }

    // MARK: Notices

    /// The tool list never changes while the server runs, and clients ask for a task's state themselves. So a stream carries no notices:
    /// this says that none of the wanted kinds will come, and `streamEnd` closes the stream when the server stops.
    static func streamStart(_ id: RequestID) -> MCPMessage {
        MCPMessage(body: ["jsonrpc": "2.0", "method": "notifications/subscriptions/acknowledged",
                          "params": ["_meta": [subscriptionKey: MCPMessage.place], "notifications": [:]]], id: id)
    }
    func streamEnd(_ id: RequestID) -> MCPMessage {
        Self.answer(id, ["resultType": "complete", "_meta": ["io.modelcontextprotocol/serverInfo": serverInfo, Self.subscriptionKey: MCPMessage.place]])
    }
}
