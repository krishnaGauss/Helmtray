import Foundation

/// Everything Helmtray knows about one client's MCP servers.
struct MCPClientSnapshot: Identifiable, Hashable, Sendable {
    let client: MCPClient
    let configPath: String
    /// Enabled servers from the config plus disabled ones from the vault, sorted by name.
    var servers: [MCPServerEntry]
    var errorMessage: String?

    var id: String { client.id }
}

protocol MCPConfigServicing: Sendable {
    func loadSnapshots(projectRoot: String?) async -> [MCPClientSnapshot]
    /// - Returns: the backup file written by this call, if it was the first write to that config.
    @discardableResult
    func setEnabled(_ enabled: Bool, name: String, client: MCPClient) async throws -> URL?
    func loadClusters() async throws -> [MCPCluster]
    func saveClusters(_ clusters: [MCPCluster]) async throws
}

/// Reads and edits `mcpServers` in client configs without touching anything else.
/// Disabling moves the full server object into the vault; enabling restores it verbatim.
actor MCPConfigService: MCPConfigServicing {
    private let home: URL
    private let vault: MCPVaultStore
    /// Resolved config paths already backed up during this app session.
    private var backedUpPaths: Set<String> = []
    private let maxAttempts = 3

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, vault: MCPVaultStore = MCPVaultStore()) {
        self.home = home
        self.vault = vault
    }

    // MARK: Reading

    func detectedClients(projectRoot: String?) -> [MCPClient] {
        var clients = MCPClient.globalClients
        if let projectRoot { clients.insert(.project(rootPath: projectRoot), at: 0) }
        return clients.filter { FileManager.default.fileExists(atPath: $0.configURL(home: home).path) }
    }

    func loadSnapshots(projectRoot: String?) async -> [MCPClientSnapshot] {
        var snapshots: [MCPClientSnapshot] = []
        for client in detectedClients(projectRoot: projectRoot) {
            snapshots.append(await snapshot(for: client))
        }
        return snapshots
    }

    private func snapshot(for client: MCPClient) async -> MCPClientSnapshot {
        let url = client.configURL(home: home)
        var result = MCPClientSnapshot(client: client, configPath: url.path, servers: [])
        do {
            let servers = try JSONConfigFile.read(url).servers()
            var entries = servers.compactMap { name, object in
                MCPServerEntry(name: name, client: client, object: object, inConfig: true)
            }
            let vaulted = try await vault.disabledServers(clientID: client.id)
            for (name, data) in vaulted where servers[name] == nil {
                if let object = try? JSONSerialization.jsonObject(with: data),
                   let entry = MCPServerEntry(name: name, client: client, object: object, inConfig: false) {
                    entries.append(entry)
                }
            }
            result.servers = entries.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        } catch {
            result.errorMessage = error.localizedDescription
        }
        return result
    }

    // MARK: Toggling

    @discardableResult
    func setEnabled(_ enabled: Bool, name: String, client: MCPClient) async throws -> URL? {
        let url = client.configURL(home: home)
        for attempt in 1...maxAttempts {
            do {
                return enabled
                    ? try await enable(name: name, client: client, url: url)
                    : try await disable(name: name, client: client, url: url)
            } catch let error as JSONConfigError where error.isConcurrentModification && attempt < maxAttempts {
                continue // another app wrote the file between our read and write; re-read and retry
            }
        }
        return nil
    }

    private func disable(name: String, client: MCPClient, url: URL) async throws -> URL? {
        var document = try JSONConfigFile.read(url)
        var servers = try document.servers()
        guard let object = servers[name] else {
            if try await vault.config(name: name, clientID: client.id) != nil { return nil } // already off
            throw JSONConfigError.serverNotFound(name: name)
        }
        // Vault first: if the config write then fails, nothing is lost.
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        try await vault.store(data, name: name, clientID: client.id)

        servers.removeValue(forKey: name)
        document.setServers(servers)
        return try commit(document)
    }

    private func enable(name: String, client: MCPClient, url: URL) async throws -> URL? {
        var document = try JSONConfigFile.read(url)
        var servers = try document.servers()

        if let existing = servers[name] as? [String: Any] {
            try await vault.remove(name: name, clientID: client.id) // drop any stale copy
            guard (existing["disabled"] as? Bool) == true else { return nil } // already on
            servers[name] = Self.clearingNativeDisable(existing)
        } else {
            guard let data = try await vault.config(name: name, clientID: client.id),
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { throw JSONConfigError.serverNotFound(name: name) }
            servers[name] = Self.clearingNativeDisable(object)
        }

        document.setServers(servers)
        let backup = try commit(document)
        try await vault.remove(name: name, clientID: client.id)
        return backup
    }

    /// Writes the document, backing it up first if this is the session's first write to it.
    private func commit(_ document: JSONConfigDocument) throws -> URL? {
        let path = document.url.path
        let backup = try JSONConfigFile.write(document, backup: !backedUpPaths.contains(path))
        backedUpPaths.insert(path)
        return backup
    }

    /// Turning a server on also clears a client-native `"disabled": true` flag.
    private static func clearingNativeDisable(_ object: [String: Any]) -> [String: Any] {
        guard (object["disabled"] as? Bool) == true else { return object }
        var copy = object
        copy.removeValue(forKey: "disabled")
        return copy
    }

    // MARK: Clusters

    func loadClusters() async throws -> [MCPCluster] {
        try await vault.allClusters()
    }

    func saveClusters(_ clusters: [MCPCluster]) async throws {
        try await vault.saveClusters(clusters)
    }
}
