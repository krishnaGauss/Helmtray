import Foundation
import Testing
@testable import Helmtray

@Suite("MCP JSON-RPC parsing")
struct MCPJSONRPCTests {
    static let toolsResponse = """
    {"jsonrpc":"2.0","id":2,"result":{"tools":[
      {"name":"create_issue","description":"Create a GitHub issue","inputSchema":{"type":"object","properties":{"title":{"type":"string"}}}},
      {"name":"list_repos","description":"List repositories","inputSchema":{"type":"object"}}
    ],"nextCursor":"page-2"}}
    """

    @Test("Plain JSON tools/list response: tools, cursor and id matching")
    func plainJSON() throws {
        let response = try #require(MCPJSONRPC.response(in: Data(Self.toolsResponse.utf8), id: 2))
        let page = try MCPJSONRPC.toolsPage(from: response)
        #expect(page.tools.count == 2)
        #expect(page.nextCursor == "page-2")
        #expect(MCPJSONRPC.response(in: Data(Self.toolsResponse.utf8), id: 1) == nil)
    }

    @Test("Notifications, server requests and log lines are not responses")
    func skipsNonResponses() {
        let notification = #"{"jsonrpc":"2.0","method":"notifications/message","params":{}}"#
        let serverRequest = #"{"jsonrpc":"2.0","id":2,"method":"roots/list"}"#
        #expect(MCPJSONRPC.response(in: Data(notification.utf8), id: 2) == nil)
        #expect(MCPJSONRPC.response(in: Data(serverRequest.utf8), id: 2) == nil)
        #expect(MCPJSONRPC.response(in: Data("Server listening on stdio".utf8), id: 2) == nil)
        #expect(MCPJSONRPC.response(in: Data(#"{"jsonrpc":"2.0","id":"2","result":{}}"#.utf8), id: 2) != nil)
    }

    @Test("SSE frames: skips other events, joins multi-line data, finds the matching id")
    func sse() throws {
        let compact = Self.toolsResponse.replacingOccurrences(of: "\n", with: "")
        let split = compact.range(of: #""result""#)!.lowerBound // a structural spot, so the joining \n is whitespace
        let stream = """
        event: message\r
        data: {"jsonrpc":"2.0","method":"notifications/progress","params":{}}\r
        \r
        : keep-alive comment
        id: 7
        event: message
        data: {"jsonrpc":"2.0","id":1,"result":{}}

        event: message
        data: \(compact[..<split])
        data:\(compact[split...])

        """
        #expect(MCPJSONRPC.sseDataPayloads(in: stream).count == 3)
        let response = try #require(MCPJSONRPC.response(inSSE: stream, id: 2))
        #expect(try MCPJSONRPC.toolsPage(from: response).tools.count == 2)
        #expect(MCPJSONRPC.response(inSSE: stream, id: 9) == nil)
    }

    @Test("JSON-RPC errors and malformed results throw")
    func errors() {
        let error = try! #require(MCPJSONRPC.response(
            in: Data(#"{"jsonrpc":"2.0","id":2,"error":{"code":-32001,"message":"Session not found"}}"#.utf8), id: 2))
        #expect(throws: MCPProbeError.rpc("Session not found")) { try MCPJSONRPC.toolsPage(from: error) }
        let noTools = try! #require(MCPJSONRPC.response(in: Data(#"{"jsonrpc":"2.0","id":2,"result":{}}"#.utf8), id: 2))
        #expect(throws: MCPProbeError.malformedResponse) { try MCPJSONRPC.toolsPage(from: noTools) }
    }

    @Test("Token estimate is compact JSON bytes / 4, at least 1")
    func estimate() throws {
        let tools: [Any] = [["name": "a"], ["name": "b", "description": "xyz"]]
        // [{"name":"a"},{"description":"xyz","name":"b"}] → 47 bytes → 11 tokens
        let compact = try JSONSerialization.data(withJSONObject: tools, options: [.sortedKeys])
        #expect(compact.count == 47)
        #expect(MCPJSONRPC.estimate(tools: tools) == MCPToolsListing(toolCount: 2, estimatedTokens: 11))
        #expect(MCPJSONRPC.estimate(tools: []) == MCPToolsListing(toolCount: 0, estimatedTokens: 1))
    }

    @Test("Requests are newline-safe compact JSON with the pinned protocol fields")
    func builders() throws {
        let initialize = try jsonObject(MCPJSONRPC.initialize(id: 1))
        let params = try #require(initialize["params"] as? [String: Any])
        #expect(params["protocolVersion"] as? String == "2025-11-25")
        #expect((params["clientInfo"] as? [String: String]) == ["name": "Helmtray", "version": "1.0"])
        #expect((params["capabilities"] as? [String: Any])?.isEmpty == true)
        #expect(String(decoding: MCPJSONRPC.toolsList(id: 1, cursor: nil), as: UTF8.self)
            == #"{"id":1,"jsonrpc":"2.0","method":"tools/list"}"#)
        #expect(!MCPJSONRPC.initialize(id: 1).contains(0x0A))
    }

    @Test("Probe targets share a hash across clients for the same command + args + url")
    func targetHash() throws {
        let config: [String: Any] = ["command": "npx", "args": ["-y", "@acme/mcp"], "env": ["TOKEN": "1"]]
        let a = try #require(MCPProbeTarget(config: config, transport: .stdio))
        let b = try #require(MCPProbeTarget(config: ["command": "npx", "args": ["-y", "@acme/mcp"]], transport: .stdio))
        let c = try #require(MCPProbeTarget(config: ["command": "npx", "args": ["-y", "@acme/other"]], transport: .stdio))
        #expect(a.configHash == b.configHash)
        #expect(a.configHash != c.configHash)
        #expect(a.configHash.count == 64)
        guard case let .stdio(_, _, environment, _) = a.endpoint else { Issue.record("not stdio"); return }
        #expect(environment == ["TOKEN": "1"])

        let http = try #require(MCPProbeTarget(
            config: ["url": "https://mcp.example.com/mcp", "headers": ["Authorization": "Bearer x"]], transport: .http))
        guard case let .http(url, headers) = http.endpoint else { Issue.record("not http"); return }
        #expect(url.host == "mcp.example.com")
        #expect(headers["Authorization"] == "Bearer x")
        #expect(!(MCPProbeTarget(config: ["url": "https://x/sse"], transport: .sse)?.isProbeable ?? true))
        #expect(MCPProbeTarget(config: [:], transport: .stdio) == nil)
    }

    @Test("Probe environment keeps PATH searchable and lets the config win")
    func environment() {
        let merged = StdioMCPProbe.mergedEnvironment(["API_KEY": "k", "HOME": "/custom"],
                                                     base: ["PATH": "/usr/bin:/bin", "HOME": "/Users/me"])
        #expect(merged["API_KEY"] == "k")
        #expect(merged["HOME"] == "/custom")
        #expect(merged["PATH"]?.hasPrefix("/usr/bin:/bin:") == true)
        #expect(merged["PATH"]?.contains("/opt/homebrew/bin") == true)
        #expect(StdioMCPProbe.resolveExecutable("sh", path: "/nope:/bin") == "/bin/sh")
        #expect(StdioMCPProbe.resolveExecutable("definitely-missing-cmd", path: "/bin") == nil)
    }
}

// MARK: - Live probes against throwaway local servers

private let python = "/usr/bin/python3"

/// A minimal newline-delimited stdio MCP server. Writes "<pid> <child pid>" to argv[1], spawns a
/// `sleep` grandchild (to check the process-group kill), logs to stdout, paginates tools/list.
/// Modes: `normal`, `stubborn` (ignores SIGTERM), `silent` (never answers).
private let stdioServer = #"""
import json, os, signal, subprocess, sys
mode = sys.argv[2]
if mode == "stubborn":
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
child = subprocess.Popen(["/bin/sleep", "30"])
with open(sys.argv[1], "w") as f:
    f.write(f"{os.getpid()} {child.pid}")
print("fake server starting", flush=True)
def tool(name):
    return {"name": name, "description": "Tool " + name, "inputSchema": {"type": "object"}}
while True:
    line = sys.stdin.readline()
    if not line:
        if mode == "stubborn":
            signal.pause()
        break
    if mode == "silent":
        continue
    msg = json.loads(line)
    method, mid = msg.get("method"), msg.get("id")
    if method == "initialize":
        result = {"protocolVersion": "2025-11-25", "capabilities": {"tools": {}}, "serverInfo": {"name": "fake", "version": "1"}}
    elif method == "tools/list":
        cursor = (msg.get("params") or {}).get("cursor")
        result = {"tools": [tool("a"), tool("b")], "nextCursor": "p2"} if cursor is None else {"tools": [tool("c")]}
    else:
        continue
    print(json.dumps({"jsonrpc": "2.0", "method": "notifications/message", "params": {"level": "info"}}), flush=True)
    print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": result}), flush=True)
"""#

/// Streamable HTTP server. `session` mode rejects stateless 2026-07-28 requests with 400, then serves
/// initialize (JSON + Mcp-Session-Id) and tools/list (SSE). `stateless` mode answers tools/list directly.
/// `auth` mode always returns 401. Prints its port on the first line.
private let httpServer = #"""
import json, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
mode = sys.argv[1]
TOOLS = [{"name": n, "description": "Tool " + n, "inputSchema": {"type": "object"}} for n in ("x", "y", "z", "w")]
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def send(self, code, body=b"", ctype="application/json", headers=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for k, v in (headers or {}).items(): self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)
    def do_DELETE(self):
        self.send(200 if self.headers.get("Mcp-Session-Id") == "abc" else 404)
    def do_POST(self):
        msg = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        version = self.headers.get("MCP-Protocol-Version")
        if mode == "auth":
            return self.send(401, b'{"error":"unauthorized"}')
        if version == "2026-07-28":
            if mode == "stateless" and self.headers.get("Mcp-Method") == "tools/list":
                return self.send(200, json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": {"tools": TOOLS}}).encode())
            return self.send(400, b'{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"Bad Request: No valid session ID"}}')
        method = msg.get("method")
        if method == "initialize":
            body = {"jsonrpc": "2.0", "id": msg["id"], "result": {"protocolVersion": "2025-11-25", "capabilities": {"tools": {}}, "serverInfo": {"name": "h", "version": "1"}}}
            return self.send(200, json.dumps(body).encode(), headers={"Mcp-Session-Id": "abc"})
        if self.headers.get("Mcp-Session-Id") != "abc":
            return self.send(400, b'{"jsonrpc":"2.0","id":null,"error":{"code":-32000,"message":"Missing session"}}')
        if method == "notifications/initialized":
            return self.send(202)
        if method == "tools/list":
            note = json.dumps({"jsonrpc": "2.0", "method": "notifications/message", "params": {}})
            reply = json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": {"tools": TOOLS}})
            stream = f"event: message\ndata: {note}\n\nevent: message\ndata: {reply}\n\n".encode()
            return self.send(200, stream, ctype="text/event-stream")
        self.send(404)
server = ThreadingHTTPServer(("127.0.0.1", 0), H)
print(server.server_address[1], flush=True)
server.serve_forever()
"""#

@Suite("Live MCP probes", .serialized, .enabled(if: FileManager.default.isExecutableFile(atPath: python)))
struct LiveMCPProbeTests {
    private func writeScript(_ source: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("helmtray-mcp-\(UUID().uuidString).py")
        try Data(source.utf8).write(to: url)
        return url
    }

    private func stdioTarget(script: URL, pidFile: URL, mode: String) -> MCPProbeTarget {
        MCPProbeTarget(configHash: "test", endpoint: .stdio(
            command: python, arguments: [script.path, pidFile.path, mode], environment: [:], workingDirectory: nil))
    }

    /// Whether `pid` is gone (zombies count as gone once launchd reaps them, so poll briefly).
    private func isGone(_ pid: pid_t) async throws -> Bool {
        for _ in 0..<50 {
            if kill(pid, 0) == -1 && errno == ESRCH { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    private func pids(in file: URL) throws -> [pid_t] {
        try String(contentsOf: file, encoding: .utf8).split(separator: " ").compactMap { pid_t($0) }
    }

    @Test("Stdio: handshake, pagination, then the server and its children are gone", .timeLimit(.minutes(1)))
    func stdioProbe() async throws {
        let script = try writeScript(stdioServer)
        let pidFile = script.appendingPathExtension("pid")
        defer { try? FileManager.default.removeItem(at: script); try? FileManager.default.removeItem(at: pidFile) }

        let metric = await MCPTokenProbeService().probe(stdioTarget(script: script, pidFile: pidFile, mode: "normal"))
        #expect(metric.probeError == nil)
        #expect(metric.toolCount == 3)
        #expect(metric.estimatedTokens > 10)
        for pid in try pids(in: pidFile) { #expect(try await isGone(pid), "pid \(pid) survived the probe") }
    }

    @Test("Stdio: a server ignoring SIGTERM is SIGKILLed", .timeLimit(.minutes(1)))
    func stubbornServer() async throws {
        let script = try writeScript(stdioServer)
        let pidFile = script.appendingPathExtension("pid")
        defer { try? FileManager.default.removeItem(at: script); try? FileManager.default.removeItem(at: pidFile) }

        let metric = await MCPTokenProbeService().probe(stdioTarget(script: script, pidFile: pidFile, mode: "stubborn"))
        #expect(metric.toolCount == 3)
        for pid in try pids(in: pidFile) { #expect(try await isGone(pid), "pid \(pid) survived the probe") }
    }

    @Test("Stdio: a silent server hits the hard timeout and is killed", .timeLimit(.minutes(1)))
    func silentServer() async throws {
        let script = try writeScript(stdioServer)
        let pidFile = script.appendingPathExtension("pid")
        defer { try? FileManager.default.removeItem(at: script); try? FileManager.default.removeItem(at: pidFile) }

        let clock = ContinuousClock()
        var metric: MCPProbeMetric?
        let elapsed = await clock.measure {
            metric = await MCPTokenProbeService(timeout: .seconds(1))
                .probe(stdioTarget(script: script, pidFile: pidFile, mode: "silent"))
        }
        #expect(metric?.probeError == "Timed out")
        #expect(elapsed < .seconds(4))
        for pid in try pids(in: pidFile) { #expect(try await isGone(pid), "pid \(pid) survived the probe") }
    }

    @Test("Stdio: missing commands and early exits become Unavailable, not crashes")
    func stdioFailures() async {
        let service = MCPTokenProbeService(timeout: .seconds(2))
        let missing = await service.probe(MCPProbeTarget(configHash: "m", endpoint: .stdio(
            command: "helmtray-no-such-mcp", arguments: [], environment: [:], workingDirectory: nil)))
        #expect(missing.probeError == "Command not found: helmtray-no-such-mcp")
        #expect(!missing.isAvailable)

        let exits = await service.probe(MCPProbeTarget(configHash: "e", endpoint: .stdio(
            command: "/usr/bin/false", arguments: [], environment: [:], workingDirectory: nil)))
        #expect(exits.probeError == MCPProbeError.serverExited.localizedDescription)
    }

    // MARK: HTTP

    private func startHTTPServer(mode: String) throws -> (Process, URL, URL) {
        let script = try writeScript(httpServer)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = ["-u", script.path, mode]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        var buffer = Data()
        while !buffer.contains(0x0A) {
            let chunk = output.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
        }
        let port = String(decoding: buffer, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (process, URL(string: "http://127.0.0.1:\(port)/mcp")!, script)
    }

    private func httpProbe(mode: String) async throws -> MCPProbeMetric {
        let (process, url, script) = try startHTTPServer(mode: mode)
        defer {
            process.terminate()
            try? FileManager.default.removeItem(at: script)
        }
        return await MCPTokenProbeService().probe(MCPProbeTarget(configHash: "h", endpoint: .http(url: url, headers: [:])))
    }

    @Test("HTTP: stateless 2026-07-28 tools/list in one POST", .timeLimit(.minutes(1)))
    func httpStateless() async throws {
        let metric = try await httpProbe(mode: "stateless")
        #expect(metric.probeError == nil)
        #expect(metric.toolCount == 4)
    }

    @Test("HTTP: rejected stateless request falls back to the session handshake with SSE", .timeLimit(.minutes(1)))
    func httpSessionFallback() async throws {
        let metric = try await httpProbe(mode: "session")
        #expect(metric.probeError == nil)
        #expect(metric.toolCount == 4)
    }

    @Test("HTTP: 401 reports missing auth instead of failing hard", .timeLimit(.minutes(1)))
    func httpAuth() async throws {
        let metric = try await httpProbe(mode: "auth")
        #expect(metric.probeError == MCPProbeError.needsAuthorization.localizedDescription)
    }

    @Test("HTTP: nothing listening is Unavailable")
    func httpUnreachable() async {
        let metric = await MCPTokenProbeService(timeout: .seconds(2)).probe(MCPProbeTarget(
            configHash: "u", endpoint: .http(url: URL(string: "http://127.0.0.1:9/mcp")!, headers: [:])))
        #expect(metric.probeError == "Unreachable")
    }
}
