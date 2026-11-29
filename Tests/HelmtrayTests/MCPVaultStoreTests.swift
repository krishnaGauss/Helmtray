import Foundation
import Testing
@testable import Helmtray

@Suite("MCP vault")
struct MCPVaultStoreTests {
    @Test("Disabled configs and clusters persist across instances")
    func persistence() async throws {
        let home = try TempHome()
        defer { home.remove() }
        let config = Data(#"{"args":["-y"],"command":"npx"}"#.utf8)
        let cluster = MCPCluster(name: "Frontend", serverIDs: ["cursor/figma", "claude-code/github"])

        let first = MCPVaultStore(fileURL: home.vaultURL)
        try await first.store(config, name: "figma", clientID: "cursor")
        try await first.saveClusters([cluster])

        let second = MCPVaultStore(fileURL: home.vaultURL)
        let stored = try #require(try await second.config(name: "figma", clientID: "cursor"))
        #expect(try jsonEqual(stored, config))
        #expect(try await second.allClusters() == [cluster])
        #expect(try home.permissions(of: home.vaultURL.deletingLastPathComponent()) == 0o700)
    }

    @Test("Removing the last server for a client drops the client key")
    func removal() async throws {
        let home = try TempHome()
        defer { home.remove() }
        let vault = MCPVaultStore(fileURL: home.vaultURL)
        try await vault.store(Data(#"{"command":"a"}"#.utf8), name: "a", clientID: "cursor")
        try await vault.remove(name: "a", clientID: "cursor")
        #expect(try await vault.disabledServers(clientID: "cursor").isEmpty)
        let root = try jsonObject(Data(contentsOf: home.vaultURL))
        #expect((root["disabled"] as? [String: Any])?.isEmpty == true)
    }

    @Test("A corrupt vault is never overwritten")
    func corruptVault() async throws {
        let home = try TempHome()
        defer { home.remove() }
        try FileManager.default.createDirectory(at: home.vaultURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: home.vaultURL)

        let vault = MCPVaultStore(fileURL: home.vaultURL)
        await #expect(throws: MCPVaultError.self) {
            try await vault.store(Data("{}".utf8), name: "a", clientID: "cursor")
        }
        #expect(String(decoding: try Data(contentsOf: home.vaultURL), as: UTF8.self) == "not json")
    }

    @Test("Disabling with a corrupt vault leaves the client config untouched")
    func corruptVaultBlocksDisable() async throws {
        let home = try TempHome()
        defer { home.remove() }
        try home.write(#"{"mcpServers":{"a":{"command":"a"}}}"#, for: .cursor)
        let before = try home.read(.cursor)
        try FileManager.default.createDirectory(at: home.vaultURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{broken".utf8).write(to: home.vaultURL)

        await #expect(throws: MCPVaultError.self) {
            try await home.makeService().setEnabled(false, name: "a", client: .cursor)
        }
        #expect(try home.read(.cursor) == before)
    }

    @Test("Probe metrics and per-project model choices persist next to disabled servers")
    func budgetPersistence() async throws {
        let home = try TempHome()
        defer { home.remove() }
        let probedAt = Date(timeIntervalSince1970: 1_790_000_000)
        let ok = MCPProbeMetric.success(configHash: "abc", toolCount: 20, estimatedTokens: 7_100, at: probedAt)
        let failed = MCPProbeMetric.failure(configHash: "def", error: "Needs sign-in", at: probedAt)

        let first = MCPVaultStore(fileURL: home.vaultURL)
        try await first.store(Data(#"{"command":"a"}"#.utf8), name: "a", clientID: "cursor")
        try await first.storeProbeMetric(ok)
        try await first.storeProbeMetric(failed)
        try await first.setSelectedModelID("claude-opus-5-5", projectKey: MCPVaultStore.globalProjectKey)
        try await first.setSelectedModelID("custom:128000", projectKey: "/code/shop")

        let second = MCPVaultStore(fileURL: home.vaultURL)
        #expect(try await second.probeMetrics() == ["abc": ok, "def": failed])
        #expect(try await second.selectedModelID(projectKey: "*") == "claude-opus-5-5")
        #expect(try await second.selectedModelID(projectKey: "/code/shop") == "custom:128000")
        #expect(try await second.selectedModelID(projectKey: "/code/other") == nil)
        #expect(try await second.config(name: "a", clientID: "cursor") != nil)
        #expect(try home.permissions(of: home.vaultURL) == 0o600)
    }
}

@Suite("MCP entry parsing")
struct MCPServerEntryTests {
    @Test("Transport detection", arguments: [
        (#"{"command":"npx"}"#, MCPServerEntry.Transport.stdio),
        (#"{"url":"https://x.dev/mcp"}"#, .http),
        (#"{"type":"sse","url":"https://x.dev/sse"}"#, .sse),
        (#"{"type":"streamable-http","url":"https://x.dev"}"#, .http),
        (#"{"serverUrl":"https://windsurf.dev/mcp"}"#, .http),
    ])
    func transport(json: String, expected: MCPServerEntry.Transport) throws {
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
        let entry = try #require(MCPServerEntry(name: "s", client: .cursor, object: object, inConfig: true))
        #expect(entry.transport == expected)
    }

    @Test("Summary shows command and args but never env values")
    func summaryHidesEnv() throws {
        let json = #"{"command":"npx","args":["-y","server-github"],"env":{"TOKEN":"ghp_secret"}}"#
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
        let entry = try #require(MCPServerEntry(name: "github", client: .claudeCode, object: object, inConfig: true))
        #expect(entry.summary == "npx -y server-github")
        #expect(!entry.summary.contains("ghp_secret"))
        #expect(entry.id == "claude-code/github")
    }
}
