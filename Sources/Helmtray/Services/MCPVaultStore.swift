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

/// Holds disabled MCP server definitions and user clusters in
/// `~/Library/Application Support/Helmtray/vault.json` (mode 0600 — definitions may carry API keys in `env`).
///
/// Layout: `{ "version": 1, "disabled": { "<client-id>": { "<name>": {…} } }, "clusters": [ … ] }`
actor MCPVaultStore {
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
