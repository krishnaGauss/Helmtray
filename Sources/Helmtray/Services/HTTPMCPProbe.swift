import Foundation

/// Reads `tools/list` from a Streamable HTTP MCP server.
///
/// Tries stateless MCP `2026-07-28` first (a single POST). If the server rejects that (4xx other than
/// 401/403, or a JSON-RPC error), falls back to the `2025-11-25` session handshake: `initialize`, keep the
/// `Mcp-Session-Id`, `notifications/initialized`, `tools/list`, then `DELETE` the session.
/// Both `application/json` and `text/event-stream` responses are accepted.
struct HTTPMCPProbe: Sendable {
    let session: URLSession

    func listTools(url: URL, headers: [String: String]) async throws -> MCPToolsListing {
        do {
            return try await statelessListTools(url: url, headers: headers)
        } catch is StatelessRejected {
            return try await sessionListTools(url: url, headers: headers)
        }
    }

    private struct StatelessRejected: Error {}

    // MARK: Stateless (2026-07-28)

    private func statelessListTools(url: URL, headers: [String: String]) async throws -> MCPToolsListing {
        let extra = ["MCP-Protocol-Version": MCPJSONRPC.statelessProtocolVersion, "Mcp-Method": "tools/list"]
        var tools: [Any] = []
        var cursor: String?
        var id = 1
        repeat {
            let reply = try await post(url, headers: headers, extra: extra,
                                       body: MCPJSONRPC.toolsList(id: id, cursor: cursor), expecting: id)
            let isFirst = id == 1
            switch reply.status {
            case 401, 403: throw MCPProbeError.needsAuthorization
            case 200..<300: break
            case 400..<500 where isFirst: throw StatelessRejected()
            default: throw MCPProbeError.http(status: reply.status)
            }
            guard let message = reply.message else {
                if isFirst { throw StatelessRejected() }
                throw MCPProbeError.malformedResponse
            }
            let page: (tools: [Any], nextCursor: String?)
            do {
                page = try MCPJSONRPC.toolsPage(from: message)
            } catch where isFirst {
                throw StatelessRejected()
            }
            tools += page.tools
            cursor = page.nextCursor
            id += 1
        } while cursor != nil && id - 1 < MCPJSONRPC.maxPages
        return MCPJSONRPC.estimate(tools: tools)
    }

    // MARK: Session (2025-11-25)

    private func sessionListTools(url: URL, headers: [String: String]) async throws -> MCPToolsListing {
        let initReply = try await post(url, headers: headers, extra: [:],
                                       body: MCPJSONRPC.initialize(id: 1), expecting: 1)
        try Self.checkStatus(initReply.status)
        guard let initMessage = initReply.message else { throw MCPProbeError.malformedResponse }
        try MCPJSONRPC.checkError(initMessage)

        let sessionID = initReply.response?.value(forHTTPHeaderField: "Mcp-Session-Id")
        let version = (initMessage["result"] as? [String: Any])?["protocolVersion"] as? String
            ?? MCPJSONRPC.sessionProtocolVersion
        var extra = ["MCP-Protocol-Version": version]
        if let sessionID { extra["Mcp-Session-Id"] = sessionID }

        do {
            _ = try await post(url, headers: headers, extra: extra,
                               body: MCPJSONRPC.notification(method: "notifications/initialized"), expecting: nil)
            var tools: [Any] = []
            var cursor: String?
            var id = 2
            repeat {
                let reply = try await post(url, headers: headers, extra: extra,
                                           body: MCPJSONRPC.toolsList(id: id, cursor: cursor), expecting: id)
                try Self.checkStatus(reply.status)
                guard let message = reply.message else { throw MCPProbeError.malformedResponse }
                let page = try MCPJSONRPC.toolsPage(from: message)
                tools += page.tools
                cursor = page.nextCursor
                id += 1
            } while cursor != nil && id - 2 < MCPJSONRPC.maxPages
            endSession(url: url, headers: headers, extra: extra, sessionID: sessionID)
            return MCPJSONRPC.estimate(tools: tools)
        } catch {
            endSession(url: url, headers: headers, extra: extra, sessionID: sessionID)
            throw error
        }
    }

    /// Best-effort `DELETE` so the server can free the session; never awaited.
    private func endSession(url: URL, headers: [String: String], extra: [String: String], sessionID: String?) {
        guard sessionID != nil else { return }
        var request = Self.request(url: url, headers: headers, extra: extra)
        request.httpMethod = "DELETE"
        request.timeoutInterval = 2
        let session = session
        Task.detached(priority: .utility) { _ = try? await session.data(for: request) }
    }

    private static func checkStatus(_ status: Int) throws {
        switch status {
        case 200..<300: return
        case 401, 403: throw MCPProbeError.needsAuthorization
        default: throw MCPProbeError.http(status: status)
        }
    }

    // MARK: Transport

    private struct Reply {
        let response: HTTPURLResponse?
        let message: [String: Any]?
        var status: Int { response?.statusCode ?? 0 }
    }

    private static func request(url: URL, headers: [String: String], extra: [String: String]) -> URLRequest {
        var request = URLRequest(url: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        for (name, value) in extra { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    /// POSTs one JSON-RPC message. With `expecting`, reads the body (JSON or SSE) until that response id.
    private func post(
        _ url: URL, headers: [String: String], extra: [String: String], body: Data, expecting id: Int?
    ) async throws -> Reply {
        var request = Self.request(url: url, headers: headers, extra: extra)
        request.httpMethod = "POST"
        request.httpBody = body

        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() } // SSE streams may stay open after our response
        let http = response as? HTTPURLResponse
        guard let id, let http, (200..<300).contains(http.statusCode) else {
            return Reply(response: http, message: nil)
        }

        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if contentType.contains("text/event-stream") {
            return Reply(response: http, message: try await Self.readSSE(bytes, id: id))
        }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > MCPJSONRPC.maxResponseBytes { throw MCPProbeError.responseTooLarge }
        }
        return Reply(response: http, message: MCPJSONRPC.response(in: data, id: id))
    }

    /// Accumulates `data:` lines per event and returns as soon as the matching response parses.
    private static func readSSE(_ bytes: URLSession.AsyncBytes, id: Int) async throws -> [String: Any]? {
        var eventData: [String] = []
        var total = 0
        for try await line in bytes.lines {
            total += line.utf8.count
            if total > MCPJSONRPC.maxResponseBytes { throw MCPProbeError.responseTooLarge }
            guard line.hasPrefix("data:") else {
                eventData = [] // `event:`/`id:`/blank lines start or end an event
                continue
            }
            var value = line.dropFirst(5)
            if value.hasPrefix(" ") { value = value.dropFirst() }
            eventData.append(String(value))
            if let response = MCPJSONRPC.response(in: Data(eventData.joined(separator: "\n").utf8), id: id) {
                return response
            }
        }
        return nil
    }
}
