import Foundation

/// Measured `tools/list` footprint of one server.
struct MCPToolsListing: Equatable, Sendable {
    let toolCount: Int
    let estimatedTokens: Int
}

enum MCPProbeError: Error, LocalizedError, Equatable {
    case timedOut
    case commandNotFound(String)
    case launchFailed(String)
    case serverExited
    case needsAuthorization
    case http(status: Int)
    case rpc(String)
    case malformedResponse
    case responseTooLarge
    case unsupported(String)

    var errorDescription: String? {
        switch self {
        case .timedOut: "Timed out"
        case let .commandNotFound(command): "Command not found: \(command)"
        case let .launchFailed(reason): "Couldn't start: \(reason)"
        case .serverExited: "Server exited early (missing env vars?)"
        case .needsAuthorization: "Needs sign-in (OAuth or API key)"
        case let .http(status): "HTTP \(status)"
        case let .rpc(message): message
        case .malformedResponse: "Unexpected response"
        case .responseTooLarge: "Response too large"
        case let .unsupported(reason): reason
        }
    }
}

/// Pure JSON-RPC helpers for MCP probing: message builders, response matching, SSE frames, token estimate.
enum MCPJSONRPC {
    static let sessionProtocolVersion = "2025-11-25"
    static let statelessProtocolVersion = "2026-07-28"
    static let maxResponseBytes = 16 * 1024 * 1024
    static let maxPages = 20

    // MARK: Builders

    static func request(id: Int, method: String, params: [String: Any]? = nil) -> Data {
        var object: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { object["params"] = params }
        return encode(object)
    }

    static func notification(method: String) -> Data {
        encode(["jsonrpc": "2.0", "method": method])
    }

    static func initialize(id: Int) -> Data {
        request(id: id, method: "initialize", params: [
            "protocolVersion": sessionProtocolVersion,
            "capabilities": [String: Any](),
            "clientInfo": ["name": "Helmtray", "version": "1.0"],
        ])
    }

    static func toolsList(id: Int, cursor: String?) -> Data {
        request(id: id, method: "tools/list", params: cursor.map { ["cursor": $0] })
    }

    private static func encode(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    // MARK: Parsing

    /// The JSON-RPC response with `id` in one JSON message, or `nil` if it's something else
    /// (a notification, a server→client request, a log line, another id).
    static func response(in data: Data, id: Int) -> [String: Any]? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              object["method"] == nil, matches(object["id"], id) else { return nil }
        return object
    }

    /// First response with `id` in a `text/event-stream` body. Supports multi-line `data:` fields.
    static func response(inSSE text: String, id: Int) -> [String: Any]? {
        for payload in sseDataPayloads(in: text) {
            if let response = response(in: Data(payload.utf8), id: id) { return response }
        }
        return nil
    }

    /// The `data:` payload of every SSE event (lines of one event joined with `\n`).
    static func sseDataPayloads(in text: String) -> [String] {
        var payloads: [String] = []
        var current: [String] = []
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        for line in lines {
            if line.isEmpty {
                if !current.isEmpty { payloads.append(current.joined(separator: "\n")) }
                current = []
            } else if line.hasPrefix("data:") {
                var value = line.dropFirst(5)
                if value.hasPrefix(" ") { value = value.dropFirst() }
                current.append(String(value))
            }
        }
        if !current.isEmpty { payloads.append(current.joined(separator: "\n")) }
        return payloads
    }

    /// `result.tools` and `result.nextCursor` from a `tools/list` response; throws on a JSON-RPC error.
    static func toolsPage(from response: [String: Any]) throws -> (tools: [Any], nextCursor: String?) {
        try checkError(response)
        guard let result = response["result"] as? [String: Any],
              let tools = result["tools"] as? [Any] else { throw MCPProbeError.malformedResponse }
        let cursor = (result["nextCursor"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return (tools, cursor)
    }

    static func checkError(_ response: [String: Any]) throws {
        guard let error = response["error"] else { return }
        let message = (error as? [String: Any])?["message"] as? String ?? "JSON-RPC error"
        throw MCPProbeError.rpc(message)
    }

    /// `toolCount = tools.count`, `estimatedTokens = max(1, compactJSON(tools).count / 4)`.
    static func estimate(tools: [Any]) -> MCPToolsListing {
        let data = (try? JSONSerialization.data(withJSONObject: tools, options: [.sortedKeys, .withoutEscapingSlashes]))
            ?? Data()
        return MCPToolsListing(toolCount: tools.count, estimatedTokens: max(1, data.count / 4))
    }

    private static func matches(_ value: Any?, _ id: Int) -> Bool {
        switch value {
        case let number as NSNumber: number.intValue == id
        case let string as String: string == String(id)
        default: false
        }
    }
}
