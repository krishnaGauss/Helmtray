import Foundation

enum MCPVaultError: Error, LocalizedError, Equatable {
    case unreadable(path: String)

    var errorDescription: String? {
        switch self {
        case let .unreadable(path):
            "Helmtray's vault at \((path as NSString).abbreviatingWithTildeInPath) is unreadable; not overwriting it"
        }
    }
}

/// Persistence the context-budget meter needs: cached probe results and the chosen model per project.
protocol MCPBudgetStoring: Sendable {
    func probeMetrics() async throws -> [String: MCPProbeMetric]
    func storeProbeMetric(_ metric: MCPProbeMetric) async throws
    func selectedModelID(projectKey: String) async throws -> String?
    func setSelectedModelID(_ modelID: String?, projectKey: String) async throws
}

/// Holds disabled MCP server definitions, user clusters, cached `tools/list` probe metrics and the
/// selected budget model in `~/Library/Application Support/Helmtray/vault.json` (mode 0600 —
/// definitions may carry API keys in `env`).
///
/// Layout: `{ "version": 1, "disabled": { "<client-id>": { "<name>": {…} } }, "clusters": [ … ],
///            "probeMetrics": { "<config-hash>": {…} }, "selectedModels": { "<project-key>": "<model-id>" } }`
///
/// Every writer must share one instance (`shared`): each save rewrites the whole file from memory.
actor MCPVaultStore: MCPBudgetStoring {
    static let shared = MCPVaultStore()

    /// `selectedModels` key used when no project is active.
    static let globalProjectKey = "*"

    static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Helmtray/vault.json")
    }

    private let fileURL: URL
    private var isLoaded = false
    private var isCorrupt = false
    /// client id → server name → serialized server object.
    private var disabled: [String: [String: Data]] = [:]
    private var clusters: [MCPCluster] = []
    /// config hash → last probe result.
    private var metrics: [String: MCPProbeMetric] = [:]
    /// project key → model ID.
    private var selectedModels: [String: String] = [:]

    init(fileURL: URL = MCPVaultStore.defaultURL) {
        self.fileURL = fileURL
    }

    // MARK: Disabled servers

    func disabledServers(clientID: String) throws -> [String: Data] {
        try loadIfNeeded()
        return disabled[clientID] ?? [:]
    }

    func config(name: String, clientID: String) throws -> Data? {
        try loadIfNeeded()
        return disabled[clientID]?[name]
    }

    func store(_ config: Data, name: String, clientID: String) throws {
        try loadIfNeeded()
        disabled[clientID, default: [:]][name] = config
        try save()
    }

    func remove(name: String, clientID: String) throws {
        try loadIfNeeded()
        guard disabled[clientID]?[name] != nil else { return }
        disabled[clientID]?[name] = nil
        if disabled[clientID]?.isEmpty == true { disabled[clientID] = nil }
        try save()
    }

    // MARK: Clusters

    func allClusters() throws -> [MCPCluster] {
        try loadIfNeeded()
        return clusters
    }

    func saveClusters(_ updated: [MCPCluster]) throws {
        try loadIfNeeded()
        clusters = updated
        try save()
    }

    // MARK: Probe metrics

    func probeMetrics() throws -> [String: MCPProbeMetric] {
        try loadIfNeeded()
        return metrics
    }

    func storeProbeMetric(_ metric: MCPProbeMetric) throws {
        try loadIfNeeded()
        guard metrics[metric.configHash] != metric else { return }
        metrics[metric.configHash] = metric
        try save()
    }

    // MARK: Selected model

    func selectedModelID(projectKey: String) throws -> String? {
        try loadIfNeeded()
        return selectedModels[projectKey]
    }

    func setSelectedModelID(_ modelID: String?, projectKey: String) throws {
        try loadIfNeeded()
        guard selectedModels[projectKey] != modelID else { return }
        selectedModels[projectKey] = modelID
        try save()
    }

    // MARK: Persistence

    private func loadIfNeeded() throws {
        if isCorrupt { throw MCPVaultError.unreadable(path: fileURL.path) }
        guard !isLoaded else { return }

        guard let data = try? Data(contentsOf: fileURL) else {
            isLoaded = true // no vault yet
            return
        }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            isCorrupt = true
            throw MCPVaultError.unreadable(path: fileURL.path)
        }

        let rawDisabled = root["disabled"] as? [String: [String: Any]] ?? [:]
        disabled = rawDisabled.mapValues { servers in
            servers.compactMapValues { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
        }
        clusters = (root["clusters"] as? [Any] ?? []).compactMap(MCPCluster.init(jsonObject:))
        let rawMetrics = root["probeMetrics"] as? [String: Any] ?? [:]
        metrics = rawMetrics.compactMapValues(MCPProbeMetric.init(jsonObject:))
        selectedModels = root["selectedModels"] as? [String: String] ?? [:]
        isLoaded = true
    }

    private func save() throws {
        let rawDisabled = disabled.mapValues { servers in
            servers.compactMapValues { try? JSONSerialization.jsonObject(with: $0) }
        }
        let root: [String: Any] = [
            "version": 1,
            "disabled": rawDisabled,
            "clusters": clusters.map(\.jsonObject),
            "probeMetrics": metrics.mapValues(\.jsonObject),
            "selectedModels": selectedModels,
        ]
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        var data = try JSONSerialization.data(withJSONObject: root, options: JSONConfigFile.writeOptions)
        data.append(0x0A)
        try JSONConfigFile.atomicWrite(data, to: fileURL, permissions: 0o600)
    }
}
