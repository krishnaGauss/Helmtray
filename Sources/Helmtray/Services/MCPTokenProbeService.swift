import Foundation

protocol MCPTokenProbing: Sendable {
    /// Measures one server's `tools/list` footprint. Never throws: failures come back as a metric with `probeError`.
    func probe(_ target: MCPProbeTarget) async -> MCPProbeMetric
}

/// Probes stdio servers (spawned, then killed) and Streamable HTTP servers under a hard 6 s timeout.
/// Concurrency (max 2 at once) is enforced by the caller's probe queue.
struct MCPTokenProbeService: MCPTokenProbing {
    static let defaultTimeout: Duration = .seconds(6)

    private let session: URLSession
    private let timeout: Duration

    init(session: URLSession = MCPTokenProbeService.makeSession(), timeout: Duration = MCPTokenProbeService.defaultTimeout) {
        self.session = session
        self.timeout = timeout
    }

    static func makeSession(timeout: Duration = defaultTimeout) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout.timeInterval
        configuration.timeoutIntervalForResource = timeout.timeInterval
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }

    func probe(_ target: MCPProbeTarget) async -> MCPProbeMetric {
        let session = session
        let timeout = timeout
        do {
            let listing = try await Self.withTimeout(timeout) {
                switch target.endpoint {
                case let .stdio(command, arguments, environment, workingDirectory):
                    try await StdioMCPProbe.listTools(
                        command: command, arguments: arguments, environment: environment,
                        workingDirectory: workingDirectory, timeout: timeout
                    )
                case let .http(url, headers):
                    try await HTTPMCPProbe(session: session).listTools(url: url, headers: headers)
                case let .unsupported(reason):
                    throw MCPProbeError.unsupported(reason)
                }
            }
            return .success(configHash: target.configHash, toolCount: listing.toolCount,
                            estimatedTokens: listing.estimatedTokens)
        } catch {
            return .failure(configHash: target.configHash, error: Self.describe(error))
        }
    }

    static func describe(_ error: any Error) -> String {
        switch error {
        case let error as MCPProbeError:
            return error.localizedDescription
        case let error as URLError:
            switch error.code {
            case .timedOut: return MCPProbeError.timedOut.localizedDescription
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet,
                 .dnsLookupFailed:
                return "Unreachable"
            case .userAuthenticationRequired: return MCPProbeError.needsAuthorization.localizedDescription
            default: return error.localizedDescription
            }
        case is CancellationError:
            return "Cancelled"
        default:
            return error.localizedDescription
        }
    }

    /// Runs `operation`, throwing `MCPProbeError.timedOut` (and cancelling it) once `limit` passes.
    static func withTimeout<T: Sendable>(
        _ limit: Duration,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: limit)
                throw MCPProbeError.timedOut
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw MCPProbeError.timedOut }
            return result
        }
    }
}
