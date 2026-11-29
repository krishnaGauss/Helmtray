import Foundation
import Network
import os

/// What the bridge reports to the app.
enum BridgeEvent: Sendable {
    /// A blocking hook is waiting for a decision (`resolve(_:with:)`).
    case pending(ApprovalRequest)
    /// A pending request ended without a user decision (timeout, client gone, session ended).
    case expired(UUID)
    /// `Notification` / `Stop` / `StopFailure` / `SessionEnd`, already answered.
    case informational(HookContext, title: String?, message: String?)
}

enum HookBridgeError: Error, Equatable, LocalizedError {
    case noFreePort(ClosedRange<UInt16>)

    var errorDescription: String? {
        switch self {
        case let .noFreePort(range): "Ports \(range.lowerBound)–\(range.upperBound) are all busy"
        }
    }
}

/// Shared secret for `X-Helmtray-Token`, stored at `~/Library/Application Support/Helmtray/bridge-token` (0600).
enum BridgeToken {
    static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Helmtray/bridge-token")
    }

    /// 32 random bytes as 64 lowercase hex characters (`SystemRandomNumberGenerator` is CSPRNG-backed).
    static func generate() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
    }

    static func isValid(_ token: String) -> Bool {
        token.count == 64 && token.allSatisfy(\.isHexDigit)
    }

    static func loadOrCreate(at url: URL = defaultURL) throws -> String {
        if let data = FileManager.default.contents(atPath: url.path) {
            let existing = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if isValid(existing) { return existing }
        }
        let token = generate()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try JSONConfigFile.atomicWrite(Data((token + "\n").utf8), to: url, permissions: 0o600)
        return token
    }

    /// Constant-time comparison so the token can't be guessed byte by byte from timing.
    static func matches(_ candidate: String?, _ token: String) -> Bool {
        guard let candidate else { return false }
        let lhs = Array(candidate.utf8)
        let rhs = Array(token.utf8)
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

/// A parsed HTTP/1.1 request.
struct HTTPRequest: Equatable, Sendable {
    var method: String
    var path: String
    /// Lower-cased header names.
    var headers: [String: String]
    var body: Data
}

/// Minimal HTTP/1.1 parsing; pure so it can be unit-tested.
enum HTTPParser {
    static let maxBodyBytes = 8 * 1024 * 1024

    enum Result: Equatable {
        case incomplete
        case complete(HTTPRequest)
        case invalid
    }

    static func parse(_ buffer: Data) -> Result {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerEnd = buffer.range(of: separator) else {
            return buffer.count > 64 * 1024 ? .invalid : .incomplete
        }
        let head = String(decoding: buffer[buffer.startIndex..<headerEnd.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return .invalid }
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return .invalid }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0, length <= maxBodyBytes else { return .invalid }
        let bodyStart = headerEnd.upperBound
        guard buffer.count - (bodyStart - buffer.startIndex) >= length else { return .incomplete }

        let target = String(requestLine[1])
        let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
        return .complete(HTTPRequest(
            method: String(requestLine[0]).uppercased(), path: path, headers: headers,
            body: Data(buffer[bodyStart..<(bodyStart + length)])
        ))
    }

    static func response(status: Int, body: Data) -> Data {
        let reason = switch status {
        case 200: "OK"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        default: "Error"
        }
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\n"
            + "Connection: close\r\nCache-Control: no-store\r\n\r\n"
        return Data(head.utf8) + body
    }
}

/// Local HTTP endpoint for Claude Code's `type: "http"` hooks, bound to `127.0.0.1` only.
///
/// Blocking events are held open on a `CheckedContinuation` until `resolve(_:with:)`, a timeout,
/// the client hanging up, or `flushAll()` (quit) — every path answers, so Claude Code never hangs.
/// Non-blocking events are answered with `{}` before anything else happens.
actor HookBridgeServer {
    static let defaultPorts: ClosedRange<UInt16> = 47821...47830
    static let tokenHeader = "X-Helmtray-Token"
    static let hookPath = "/v1/hook"
    static let healthPath = "/v1/health"
    /// The hook's own timeout (written to settings.json).
    static let hookTimeoutSeconds = 240
    /// How long Helmtray holds a request: a few seconds under the hook timeout so the `{}` fallback
    /// always reaches Claude Code before it gives up on the request itself.
    static let defaultHoldTimeout: Duration = .seconds(hookTimeoutSeconds - 5)

    private struct Pending {
        let continuation: CheckedContinuation<HookDecision, Never>
        let sessionID: String
        let timeoutTask: Task<Void, Never>
    }

    let token: String
    let ports: ClosedRange<UInt16>
    let holdTimeout: Duration
    private let factory: ApprovalRequestFactory
    private let rules: @Sendable () async -> RiskRuleSet
    private let queue = DispatchQueue(label: "com.helmtray.hook-bridge")

    private var listener: NWListener?
    private(set) var port: UInt16?
    private var pending: [UUID: Pending] = [:]
    private var inFlightResponses = 0
    private var eventHandler: (@Sendable (BridgeEvent) async -> Void)?

    init(
        token: String,
        ports: ClosedRange<UInt16> = HookBridgeServer.defaultPorts,
        holdTimeout: Duration = HookBridgeServer.defaultHoldTimeout,
        factory: ApprovalRequestFactory = ApprovalRequestFactory(),
        rules: (@Sendable () async -> RiskRuleSet)? = nil
    ) {
        self.token = token
        self.ports = ports
        self.holdTimeout = holdTimeout
        self.factory = factory
        self.rules = rules ?? { await RiskRuleStore.shared.rules() }
    }

    func setEventHandler(_ handler: @escaping @Sendable (BridgeEvent) async -> Void) {
        eventHandler = handler
    }

    var pendingIDs: Set<UUID> { Set(pending.keys) }

    // MARK: Lifecycle

    /// Binds `preferredPort` if given and free, else the first free port in `ports`.
    @discardableResult
    func start(preferredPort: UInt16? = nil) async throws -> UInt16 {
        if let port, listener != nil { return port }
        var candidates = Array(ports)
        if let preferredPort, ports.contains(preferredPort) {
            candidates.removeAll { $0 == preferredPort }
            candidates.insert(preferredPort, at: 0)
        }
        for candidate in candidates {
            if let bound = try? await listen(on: candidate) {
                listener = bound
                port = candidate
                return candidate
            }
        }
        throw HookBridgeError.noFreePort(ports)
    }

    /// Answers everything still waiting with `{}`, then stops listening.
    func stop() async {
        await flushAll()
        listener?.cancel()
        listener = nil
        port = nil
    }

    private func listen(on port: UInt16) async throws -> NWListener {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw HookBridgeError.noFreePort(ports) }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            Task { await self?.accept(connection) }
        }

        let resumed = OSAllocatedUnfairLock(initialState: false)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            listener.stateUpdateHandler = { state in
                let result: Swift.Result<Void, any Error>?
                switch state {
                case .ready: result = .success(())
                case let .failed(error), let .waiting(error): result = .failure(error)
                case .cancelled: result = .failure(HookBridgeError.noFreePort(port...port))
                default: result = nil
                }
                guard let result, resumed.withLock({ done in defer { done = true }; return !done }) else { return }
                if case .failure = result { listener.cancel() }
                continuation.resume(with: result)
            }
            listener.start(queue: queue)
        }
        return listener
    }

    // MARK: Decisions

    /// Answers a pending request. Returns `false` if it already finished (timeout, hang-up, duplicate click).
    @discardableResult
    func resolve(_ id: UUID, with decision: HookDecision) -> Bool {
        guard let entry = pending.removeValue(forKey: id) else { return false }
        entry.timeoutTask.cancel()
        entry.continuation.resume(returning: decision)
        return true
    }

    /// Defers every pending request to the terminal and waits (≤ 1 s) for the replies to go out.
    func flushAll() async {
        for id in Array(pending.keys) {
            resolve(id, with: .deferToTerminal)
        }
        for _ in 0..<100 where inFlightResponses > 0 {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func expire(_ id: UUID) async {
        guard resolve(id, with: .deferToTerminal) else { return }
        await eventHandler?(.expired(id))
    }

    private func expireSession(_ sessionID: String) async {
        let ids = pending.filter { $0.value.sessionID == sessionID }.map(\.key)
        for id in ids { await expire(id) }
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) async {
        connection.start(queue: queue)
        let watchdog = Task {
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { connection.cancel() }
        }
        let request = await Self.readRequest(connection)
        watchdog.cancel()
        guard let request else {
            await Self.send(connection, status: 400, body: Data(#"{"error":"bad request"}"#.utf8))
            return
        }
        await route(request, on: connection)
    }

    private func route(_ request: HTTPRequest, on connection: NWConnection) async {
        switch (request.method, request.path) {
        case ("GET", Self.healthPath):
            await Self.send(connection, status: 200, body: Data(#"{"status":"ok"}"#.utf8))
        case ("POST", Self.hookPath):
            guard BridgeToken.matches(request.headers[Self.tokenHeader.lowercased()], token) else {
                await Self.send(connection, status: 401, body: Data(#"{"error":"unauthorized"}"#.utf8))
                return
            }
            await handleHook(request.body, on: connection)
        case (_, Self.hookPath), (_, Self.healthPath):
            await Self.send(connection, status: 405, body: Data(#"{"error":"method not allowed"}"#.utf8))
        default:
            await Self.send(connection, status: 404, body: Data(#"{"error":"not found"}"#.utf8))
        }
    }

    private func handleHook(_ body: Data, on connection: NWConnection) async {
        let hook: DecodedHook
        do {
            hook = try HookPayloadCodec.decode(body)
        } catch HookPayloadError.unknownEvent {
            await Self.send(connection, status: 200, body: HookPayloadCodec.emptyResponse) // newer event: no opinion
            return
        } catch {
            let message = HookPayloadCodec.serialize(["error": error.localizedDescription])
            await Self.send(connection, status: 400, body: message)
            return
        }

        if case let .informational(context, title, message) = hook {
            // Reply first: SessionEnd has a 1–3 s budget.
            await Self.send(connection, status: 200, body: HookPayloadCodec.emptyResponse)
            if context.event == .sessionEnd { await expireSession(context.sessionID) }
            await eventHandler?(.informational(context, title: title, message: message))
            return
        }

        let id = UUID()
        guard let request = factory.make(hook, id: id, rules: await rules()) else {
            await Self.send(connection, status: 200, body: HookPayloadCodec.emptyResponse)
            return
        }

        inFlightResponses += 1
        let handler = eventHandler
        let holdTimeout = holdTimeout
        let decision = await withCheckedContinuation { (continuation: CheckedContinuation<HookDecision, Never>) in
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: holdTimeout)
                guard !Task.isCancelled else { return }
                await self?.expire(id)
            }
            pending[id] = Pending(continuation: continuation, sessionID: request.sessionID, timeoutTask: timeoutTask)
            Self.watchForHangUp(connection) { [weak self] in
                Task { await self?.expire(id) }
            }
            Task { await handler?(.pending(request)) }
        }
        await Self.send(connection, status: 200, body: HookPayloadCodec.encode(decision, for: request.kind))
        inFlightResponses -= 1
    }

    // MARK: Socket IO

    private static func readRequest(_ connection: NWConnection) async -> HTTPRequest? {
        var buffer = Data()
        while true {
            guard let (chunk, isComplete) = await receive(connection) else { return nil }
            if let chunk { buffer.append(chunk) }
            switch HTTPParser.parse(buffer) {
            case let .complete(request): return request
            case .invalid: return nil
            case .incomplete: if isComplete { return nil }
            }
        }
    }

    private static func receive(_ connection: NWConnection) async -> (Data?, Bool)? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
                continuation.resume(returning: error == nil ? (data, isComplete) : nil)
            }
        }
    }

    /// Calls `onHangUp` if the client closes its side while we're still holding the request.
    private static func watchForHangUp(_ connection: NWConnection, onHangUp: @escaping @Sendable () -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { _, _, isComplete, error in
            if isComplete || error != nil { onHangUp() }
        }
    }

    private static func send(_ connection: NWConnection, status: Int, body: Data) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            connection.send(content: HTTPParser.response(status: status, body: body), contentContext: .finalMessage,
                            isComplete: true, completion: .contentProcessed { _ in continuation.resume() })
        }
        connection.cancel()
    }
}
