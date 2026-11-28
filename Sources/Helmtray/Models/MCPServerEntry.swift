import Foundation

/// One MCP server definition from a client's config (enabled) or Helmtray's vault (disabled).
struct MCPServerEntry: Identifiable, Hashable, Sendable {
    enum Transport: String, Sendable {
        case stdio
        case http
        case sse

        var label: String { rawValue }
    }

    let name: String
    let client: MCPClient
    let transport: Transport
    /// `command args…` for stdio, the URL for remote servers. Never includes `env` values.
    let summary: String
    /// The server's full JSON object, serialized. Preserved byte-for-byte semantically.
    let rawConfig: Data
    let isEnabled: Bool

    var id: String { Self.makeID(client: client, name: name) }

    static func makeID(client: MCPClient, name: String) -> String {
        "\(client.id)/\(name)"
    }

    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return true }
        return [name, summary, client.displayName, transport.label]
            .contains { $0.lowercased().contains(needle) }
    }
}

extension MCPServerEntry {
    /// Builds an entry from a decoded server object (`[String: Any]` from `JSONSerialization`).
    /// A native `"disabled": true` flag (Windsurf/Cursor) also counts as disabled.
    init?(name: String, client: MCPClient, object: Any, inConfig: Bool) {
        guard let dict = object as? [String: Any],
              let raw = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
        else { return nil }
        let nativelyDisabled = (dict["disabled"] as? Bool) == true

        self.init(
            name: name,
            client: client,
            transport: Self.transport(of: dict),
            summary: Self.summary(of: dict),
            rawConfig: raw,
            isEnabled: inConfig && !nativelyDisabled
        )
    }

    static func transport(of dict: [String: Any]) -> Transport {
        let type = (dict["type"] as? String)?.lowercased() ?? (dict["transport"] as? String)?.lowercased()
        switch type {
        case "sse": return .sse
        case "http", "streamable-http", "streamablehttp": return .http
        case "stdio": return .stdio
        default:
            return remoteURL(of: dict) != nil ? .http : .stdio
        }
    }

    static func summary(of dict: [String: Any]) -> String {
        if let url = remoteURL(of: dict) { return url }
        let command = dict["command"] as? String ?? ""
        let args = (dict["args"] as? [Any])?.map { "\($0)" } ?? []
        return ([command] + args).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func remoteURL(of dict: [String: Any]) -> String? {
        (dict["url"] as? String) ?? (dict["serverUrl"] as? String)
    }
}
