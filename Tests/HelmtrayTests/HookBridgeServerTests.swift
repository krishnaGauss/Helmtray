import Foundation
import os
import Testing
@testable import Helmtray

/// Collects bridge events so tests can wait for them.
final class BridgeEventRecorder: Sendable {
    private let events = OSAllocatedUnfairLock(initialState: [BridgeEvent]())

    var handler: @Sendable (BridgeEvent) async -> Void {
        { [events] event in events.withLock { $0.append(event) } }
    }

    var pending: [ApprovalRequest] {
        events.withLock { $0.compactMap { if case let .pending(request) = $0 { request } else { nil } } }
    }

    var expired: [UUID] {
        events.withLock { $0.compactMap { if case let .expired(id) = $0 { id } else { nil } } }
    }

    var informational: [HookEvent] {
        events.withLock { $0.compactMap { if case let .informational(context, _, _) = $0 { context.event } else { nil } } }
    }

    func waitFor(_ condition: @Sendable () -> Bool, timeout: Duration = .seconds(5)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}

@Suite("Hook bridge server (localhost HTTP)", .serialized)
struct HookBridgeServerTests {
    let token = BridgeToken.generate()

    /// A random high port range per test so parallel runs never collide with a real Helmtray.
    private func makeServer(holdTimeout: Duration = .seconds(30)) async throws -> (HookBridgeServer, UInt16, BridgeEventRecorder) {
        let base = UInt16.random(in: 50_000...60_000)
        let server = HookBridgeServer(token: token, ports: base...(base + 20), holdTimeout: holdTimeout,
                                      factory: ApprovalRequestFactory(readFile: { _ in nil }), rules: { .empty })
        let recorder = BridgeEventRecorder()
        await server.setEventHandler(recorder.handler)
        let port = try await server.start()
        return (server, port, recorder)
    }

    private func post(_ port: UInt16, body: String, token: String?) async throws -> (Int, Data) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/hook")!)
        request.httpMethod = "POST"
        request.httpBody = Data(body.utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue(token, forHTTPHeaderField: "X-Helmtray-Token") }
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? -1, data)
    }

    private func permission(_ command: String, session: String = "s1") -> String {
        """
        {"session_id":"\(session)","cwd":"/tmp","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"\(command)"}}
        """
    }

    @Test("Health check and 401 on a missing or wrong token", .timeLimit(.minutes(1)))
    func authAndHealth() async throws {
        let (server, port, _) = try await makeServer()
        let (healthData, health) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/v1/health")!)
        #expect((health as? HTTPURLResponse)?.statusCode == 200)
        #expect(try jsonEqual(healthData, Data(#"{"status":"ok"}"#.utf8)))

        #expect(try await post(port, body: permission("ls"), token: nil).0 == 401)
        #expect(try await post(port, body: permission("ls"), token: String(repeating: "0", count: 64)).0 == 401)
        #expect(try await post(port, body: "not json", token: token).0 == 400)
        await server.stop()
    }

    @Test("Concurrent requests are held, then resolved with exact Allow / Deny JSON", .timeLimit(.minutes(1)))
    func concurrentHoldAndResolve() async throws {
        let (server, port, recorder) = try await makeServer()
        async let first = post(port, body: permission("git status"), token: token)
        async let second = post(port, body: permission("rm -rf build"), token: token)

        #expect(await recorder.waitFor { recorder.pending.count == 2 })
        #expect(await server.pendingIDs.count == 2, "both connections held open")
        let requests = recorder.pending
        let safe = try #require(requests.first { $0.headline == "git status" })
        let risky = try #require(requests.first { $0.headline == "rm -rf build" })
        #expect(safe.risk.level == .low)
        #expect(risky.risk.level == .high)

        #expect(await server.resolve(risky.id, with: .deny(reason: "Not now")))
        #expect(await server.resolve(safe.id, with: .allow))
        #expect(await !server.resolve(safe.id, with: .allow), "second click is a no-op")

        let (firstStatus, firstBody) = try await first
        let (secondStatus, secondBody) = try await second
        #expect(firstStatus == 200 && secondStatus == 200)
        #expect(try jsonEqual(firstBody, Data(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#.utf8)))
        #expect(try jsonEqual(secondBody, Data(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Not now"}}}"#.utf8)))
        await server.stop()
    }

    @Test("SessionEnd answers immediately and expires that session's pending items", .timeLimit(.minutes(1)))
    func sessionEnd() async throws {
        let (server, port, recorder) = try await makeServer()
        async let held = post(port, body: permission("npm install", session: "dying"), token: token)
        #expect(await recorder.waitFor { recorder.pending.count == 1 })

        let start = ContinuousClock.now
        let (status, body) = try await post(port, body: #"{"hook_event_name":"SessionEnd","session_id":"dying","cwd":"/tmp","reason":"exit"}"#, token: token)
        #expect(ContinuousClock.now - start < .milliseconds(500))
        #expect(status == 200 && body == Data("{}".utf8))

        let (heldStatus, heldBody) = try await held
        #expect(heldStatus == 200 && heldBody == Data("{}".utf8), "falls back to the terminal")
        #expect(await recorder.waitFor { recorder.expired.count == 1 && recorder.informational == [.sessionEnd] })
        await server.stop()
    }

    @Test("Timeouts and quit (flushAll) reply {} so Claude Code never hangs", .timeLimit(.minutes(1)))
    func timeoutAndFlush() async throws {
        let (server, port, recorder) = try await makeServer(holdTimeout: .milliseconds(300))
        let (_, timedOut) = try await post(port, body: permission("ls"), token: token)
        #expect(timedOut == Data("{}".utf8))
        #expect(await recorder.waitFor { recorder.expired.count == 1 })
        await server.stop()

        let (longServer, longPort, longRecorder) = try await makeServer()
        async let held = post(longPort, body: permission("make"), token: token)
        #expect(await longRecorder.waitFor { longRecorder.pending.count == 1 })
        await longServer.flushAll()
        #expect(try await held.1 == Data("{}".utf8))
        await longServer.stop()
    }

    @Test("Elicitation and skill-shell decisions round-trip over HTTP", .timeLimit(.minutes(1)))
    func otherKinds() async throws {
        let (server, port, recorder) = try await makeServer()
        async let elicit = post(port, body: #"{"hook_event_name":"Elicitation","session_id":"s","cwd":"/tmp","mcp_server_name":"m","message":"?","mode":"form","requested_schema":{"type":"object","properties":{"name":{"type":"string"}}}}"#, token: token)
        async let skill = post(port, body: #"{"hook_event_name":"PreSkillShellCommand","session_id":"s","cwd":"/tmp","command":"ls"}"#, token: token)
        #expect(await recorder.waitFor { recorder.pending.count == 2 })
        for request in recorder.pending {
            switch request.kind {
            case .elicitation: await server.resolve(request.id, with: .elicitationAccept(content: ["name": .string("Ada")]))
            case .skillShell: await server.resolve(request.id, with: .deny(reason: "no skills"))
            case .permission: Issue.record("unexpected")
            }
        }
        #expect(try jsonEqual(await elicit.1, Data(#"{"hookSpecificOutput":{"hookEventName":"Elicitation","action":"accept","content":{"name":"Ada"}}}"#.utf8)))
        #expect(try jsonEqual(await skill.1, Data(#"{"decision":"block","reason":"no skills"}"#.utf8)))
        await server.stop()
    }

    @Test("Busy ports fall through to the next one; tokens persist")
    func portFallbackAndToken() async throws {
        let base = UInt16.random(in: 50_000...60_000)
        let first = HookBridgeServer(token: token, ports: base...(base + 5), rules: { .empty })
        let second = HookBridgeServer(token: token, ports: base...(base + 5), rules: { .empty })
        let firstPort = try await first.start()
        let secondPort = try await second.start(preferredPort: firstPort)
        #expect(secondPort != firstPort)
        await first.stop()
        await second.stop()

        let file = try TempHome().url.appendingPathComponent("bridge-token")
        let created = try BridgeToken.loadOrCreate(at: file)
        #expect(BridgeToken.isValid(created))
        #expect(try BridgeToken.loadOrCreate(at: file) == created)
        let mode = (try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o600)
    }

    @Test("HTTP parser handles split bodies and rejects oversize input")
    func parser() {
        let head = "POST /v1/hook?x=1 HTTP/1.1\r\nHost: x\r\nX-Helmtray-Token: t\r\nContent-Length: 4\r\n\r\n"
        #expect(HTTPParser.parse(Data((head + "ab").utf8)) == .incomplete)
        #expect(HTTPParser.parse(Data((head + "abcd").utf8)) == .complete(HTTPRequest(
            method: "POST", path: "/v1/hook", headers: ["host": "x", "x-helmtray-token": "t", "content-length": "4"],
            body: Data("abcd".utf8))))
        #expect(HTTPParser.parse(Data("POST / HTTP/1.1\r\nContent-Length: 999999999\r\n\r\n".utf8)) == .invalid)
    }
}
