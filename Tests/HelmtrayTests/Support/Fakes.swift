import Foundation
import os
@testable import Helmtray

/// Shell runner that answers from a closure and records every call.
final class FakeShell: ShellRunning {
    typealias Handler = @Sendable (_ executable: String, _ arguments: [String]) -> ShellResult

    private let handler: Handler
    private let recorded = OSAllocatedUnfairLock(initialState: [[String]]())

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    var calls: [[String]] { recorded.withLock { $0 } }

    func run(_ executable: String, _ arguments: [String], timeout: Duration) async throws -> ShellResult {
        recorded.withLock { $0.append([executable] + arguments) }
        return handler(executable, arguments)
    }

    static func ok(_ stdout: String) -> ShellResult {
        ShellResult(stdout: stdout, stderr: "", exitCode: 0, timedOut: false)
    }
}

final class FakeScanner: PortScanning {
    private let state: OSAllocatedUnfairLock<Result<[DevServer], PortScanError>>

    init(_ servers: [DevServer]) {
        state = OSAllocatedUnfairLock(initialState: .success(servers))
    }

    func set(_ result: Result<[DevServer], PortScanError>) {
        state.withLock { $0 = result }
    }

    func scan() async throws -> [DevServer] {
        try state.withLock { $0 }.get()
    }
}

final class FakeProcessControl: ProcessControlling {
    private let outcomes: [Int32: TerminationOutcome]
    private let recorded = OSAllocatedUnfairLock(initialState: [Int32]())

    init(outcomes: [Int32: TerminationOutcome] = [:]) {
        self.outcomes = outcomes
    }

    var terminatedPIDs: [Int32] { recorded.withLock { $0 }.sorted() }

    func terminate(pid: Int32) async -> TerminationOutcome {
        recorded.withLock { $0.append(pid) }
        return outcomes[pid] ?? .terminated
    }

    func terminateAll(_ pids: [Int32]) async -> [Int32: TerminationOutcome] {
        var result: [Int32: TerminationOutcome] = [:]
        for pid in pids { result[pid] = await terminate(pid: pid) }
        return result
    }
}

@MainActor
final class FakeSystemActions: SystemActionsProviding {
    var openedURLs: [URL] = []
    var copied: [String] = []
    var revealed: [URL] = []
    var terminals: [URL] = []
    var confirmations: [ConfirmationRequest] = []
    /// Answer given to every confirmation alert.
    var confirmAnswer = false
    var chosenDirectory: URL?

    func open(_ url: URL) { openedURLs.append(url) }
    func copyToPasteboard(_ string: String) { copied.append(string) }
    func revealInFinder(_ url: URL) { revealed.append(url) }
    func openInTerminal(_ directory: URL) { terminals.append(directory) }

    func confirm(_ request: ConfirmationRequest) -> Bool {
        confirmations.append(request)
        return confirmAnswer
    }

    func chooseDirectory(prompt: String) -> URL? { chosenDirectory }
}

extension DevServer {
    static func fixture(
        pid: Int32,
        ports: [Int],
        framework: String = "Node.js",
        rssKilobytes: Int = 10_240,
        projectRoot: String? = nil,
        worktreeRoot: String? = nil
    ) -> DevServer {
        DevServer(
            pid: pid,
            ports: ports,
            processName: "node",
            command: "node server.js",
            framework: framework,
            rssKilobytes: rssKilobytes,
            workingDirectory: worktreeRoot ?? projectRoot,
            worktreeRoot: worktreeRoot ?? projectRoot,
            projectRoot: projectRoot
        )
    }
}

// MARK: - Context budget fakes

/// Answers probes from a table keyed by stdio command (or URL), recording each probe.
final class FakeProber: MCPTokenProbing {
    private let table: [String: MCPToolsListing]
    private let recorded = OSAllocatedUnfairLock(initialState: [String]())

    init(_ table: [String: MCPToolsListing] = [:]) {
        self.table = table
    }

    var probedKeys: [String] { recorded.withLock { $0 } }

    func probe(_ target: MCPProbeTarget) async -> MCPProbeMetric {
        let key: String = switch target.endpoint {
        case let .stdio(command, _, _, _): command
        case let .http(url, _): url.absoluteString
        case let .unsupported(reason): reason
        }
        recorded.withLock { $0.append(key) }
        guard let listing = table[key] else { return .failure(configHash: target.configHash, error: "Unreachable") }
        return .success(configHash: target.configHash, toolCount: listing.toolCount,
                        estimatedTokens: listing.estimatedTokens)
    }
}

struct FakeDetector: LocalLLMDetecting {
    var models: [AIModelProfile] = []
    func detectLoadedModels() async -> [AIModelProfile] { models }
}

struct FakeCatalog: ModelCataloging {
    var models: [AIModelProfile] = [
        AIModelProfile(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5", shortName: "Sonnet 5.5",
                       provider: .anthropic, contextWindow: 1_000_000),
        AIModelProfile(id: "claude-sonnet-4-6-200k", name: "Claude Sonnet 4.6 (200K)", provider: .anthropic,
                       contextWindow: 200_000),
    ]
    func cloudModels() -> [AIModelProfile] { models }
}

actor FakeBudgetStore: MCPBudgetStoring {
    private(set) var metrics: [String: MCPProbeMetric] = [:]
    private(set) var selected: [String: String] = [:]

    init(metrics: [String: MCPProbeMetric] = [:]) {
        self.metrics = metrics
    }

    func probeMetrics() async throws -> [String: MCPProbeMetric] { metrics }
    func storeProbeMetric(_ metric: MCPProbeMetric) async throws { metrics[metric.configHash] = metric }
    func selectedModelID(projectKey: String) async throws -> String? { selected[projectKey] }
    func setSelectedModelID(_ modelID: String?, projectKey: String) async throws { selected[projectKey] = modelID }
}

extension MCPViewModel {
    /// A view model wired entirely to fakes: never touches the real vault, network or processes.
    static func testing(
        service: any MCPConfigServicing,
        prober: FakeProber = FakeProber(),
        detector: FakeDetector = FakeDetector(),
        catalog: FakeCatalog = FakeCatalog(),
        store: FakeBudgetStore = FakeBudgetStore(),
        bannerDuration: Duration = .seconds(4)
    ) -> MCPViewModel {
        MCPViewModel(service: service, prober: prober, detector: detector, catalog: catalog,
                     budgetStore: store, bannerDuration: bannerDuration)
    }
}

// MARK: - Inbox fakes

/// Records resolutions instead of answering HTTP requests.
actor FakeBridge: HookBridging {
    private(set) var resolutions: [UUID: HookDecision] = [:]
    private(set) var flushed = false
    private var handler: (@Sendable (BridgeEvent) async -> Void)?
    var port: UInt16 = 47821

    func setEventHandler(_ handler: @escaping @Sendable (BridgeEvent) async -> Void) { self.handler = handler }
    func start(preferredPort: UInt16?) async throws -> UInt16 { preferredPort ?? port }
    func resolve(_ id: UUID, with decision: HookDecision) -> Bool {
        guard resolutions[id] == nil else { return false }
        resolutions[id] = decision
        return true
    }
    func flushAll() { flushed = true }
    func emit(_ event: BridgeEvent) async { await handler?(event) }
}

@MainActor
final class FakeNotifier: AgentNotifying {
    var onAction: (@MainActor (UUID, NotificationAction) -> Void)?
    var prefersFloatingCards = true
    var presented: [UUID] = []
    var dismissed: [UUID] = []
    var announcements: [String] = []

    func prepare() {}
    func present(_ request: ApprovalRequest) { presented.append(request.id) }
    func dismiss(_ id: UUID) { dismissed.append(id) }
    func announce(title: String, body: String) { announcements.append(title) }
}

actor FakeInstaller: HookInstalling {
    private(set) var installed: (port: UInt16, token: String)?
    func status(port: UInt16, token: String) -> HookInstallStatus {
        guard let installed else { return .notInstalled }
        return installed.port == port && installed.token == token ? .installed : .outdated
    }
    func install(port: UInt16, token: String) { installed = (port, token) }
    func uninstall() { installed = nil }
}
