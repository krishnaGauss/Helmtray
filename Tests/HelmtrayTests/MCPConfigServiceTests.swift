import Foundation
import Testing
@testable import Helmtray

@Suite("MCP config engine")
struct MCPConfigServiceTests {
    /// Shaped like a real `~/.claude.json`: lots of unrelated state around `mcpServers`.
    static let claudeJSON = """
    {
      "numStartups": 412,
      "autoUpdates": false,
      "theme": "dark",
      "oauthAccount": { "emailAddress": "dev@example.com", "organizationUuid": "abc-123" },
      "projects": {
        "/Users/dev/shop": { "allowedTools": ["Bash(npm test)"], "mcpServers": { "local": { "command": "x" } } }
      },
      "tipsHistory": { "memory": 3, "ide-hotkey": 1 },
      "ratio": 0.75,
      "mcpServers": {
        "github": {
          "command": "npx",
          "args": ["-y", "@modelcontextprotocol/server-github"],
          "env": { "GITHUB_TOKEN": "ghp_secret", "DEBUG": "1" },
          "timeout": 30000,
          "alwaysAllow": true
        },
        "linear": { "type": "http", "url": "https://mcp.linear.app/mcp", "headers": { "X-Team": "Ünïcode ✓" } },
        "files": { "command": "/usr/local/bin/files-mcp", "args": ["--root", "/Users/dev"] }
      }
    }
    """

    @Test("Disable → enable round trip preserves every unrelated key and the server object")
    func losslessRoundTrip() async throws {
        let home = try TempHome()
        defer { home.remove() }
        try home.write(Self.claudeJSON, for: .claudeCode)
        let original = try home.read(.claudeCode)
        let service = home.makeService()

        try await service.setEnabled(false, name: "github", client: .claudeCode)
        let disabled = try jsonObject(home.read(.claudeCode))
        #expect((disabled["mcpServers"] as? [String: Any])?["github"] == nil)
        #expect(disabled["numStartups"] as? Int == 412)
        #expect(disabled["oauthAccount"] != nil)
        #expect(disabled["projects"] != nil, "per-project mcpServers is unrelated and untouched")

        try await service.setEnabled(true, name: "github", client: .claudeCode)
        let restored = try home.read(.claudeCode)
        #expect(try jsonEqual(restored, original))

        let text = String(decoding: restored, as: UTF8.self)
        #expect(text.contains("\"alwaysAllow\" : true"), "booleans stay booleans")
        #expect(text.contains("\"autoUpdates\" : false"))
        #expect(text.contains("https://mcp.linear.app/mcp"), "slashes are not escaped")
        #expect(text.contains("Ünïcode ✓"))
    }

    @Test(".helmtray.bak holds the original bytes and is written only on the first write")
    func backupOnFirstWriteOnly() async throws {
        let home = try TempHome()
        defer { home.remove() }
        let file = try home.write(Self.claudeJSON, for: .claudeCode)
        let original = try home.read(.claudeCode)
        let backup = JSONConfigFile.backupURL(for: file)
        let service = home.makeService()

        #expect(!FileManager.default.fileExists(atPath: backup.path))
        let first = try await service.setEnabled(false, name: "github", client: .claudeCode)
        #expect(first == backup)
        #expect(try Data(contentsOf: backup) == original)

        let second = try await service.setEnabled(false, name: "files", client: .claudeCode)
        #expect(second == nil)
        #expect(try Data(contentsOf: backup) == original, "later writes don't replace the session backup")
        #expect(backup.lastPathComponent == ".claude.json.helmtray.bak")
    }

    @Test("Disabled definitions live in the vault and are restored verbatim")
    func vaultRoundTrip() async throws {
        let home = try TempHome()
        defer { home.remove() }
        try home.write(Self.claudeJSON, for: .claudeCode)
        let originalServer = try #require((jsonObject(home.read(.claudeCode))["mcpServers"] as? [String: Any])?["github"])
        let service = home.makeService()

        try await service.setEnabled(false, name: "github", client: .claudeCode)
        let vault = try jsonObject(Data(contentsOf: home.vaultURL))
        let vaulted = try #require(((vault["disabled"] as? [String: Any])?["claude-code"] as? [String: Any])?["github"])
        #expect(NSDictionary(dictionary: vaulted as! [String: Any]) == NSDictionary(dictionary: originalServer as! [String: Any]))

        let snapshot = try #require(await service.loadSnapshots(projectRoot: nil).first { $0.client == .claudeCode })
        let entry = try #require(snapshot.servers.first { $0.name == "github" })
        #expect(!entry.isEnabled)
        #expect(snapshot.servers.map(\.name) == ["files", "github", "linear"])

        try await service.setEnabled(true, name: "github", client: .claudeCode)
        let restored = try #require((jsonObject(home.read(.claudeCode))["mcpServers"] as? [String: Any])?["github"])
        #expect(NSDictionary(dictionary: restored as! [String: Any]) == NSDictionary(dictionary: originalServer as! [String: Any]))
        let vaultAfter = try jsonObject(Data(contentsOf: home.vaultURL))
        #expect((vaultAfter["disabled"] as? [String: Any])?["claude-code"] == nil)
    }

    @Test("POSIX permissions are preserved; vault is 0600")
    func permissions() async throws {
        let home = try TempHome()
        defer { home.remove() }
        let file = try home.write(Self.claudeJSON, for: .claudeCode, permissions: 0o600)
        try await home.makeService().setEnabled(false, name: "github", client: .claudeCode)

        #expect(try home.permissions(of: file) == 0o600)
        #expect(try home.permissions(of: JSONConfigFile.backupURL(for: file)) == 0o600)
        #expect(try home.permissions(of: home.vaultURL) == 0o600)
    }

    @Test("Symlinked configs are edited in place; the symlink survives")
    func symlinks() async throws {
        let home = try TempHome()
        defer { home.remove() }
        let real = home.url.appendingPathComponent("dotfiles/cursor-mcp.json")
        try FileManager.default.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"mcpServers":{"a":{"command":"a"}},"keep":1}"#.utf8).write(to: real)
        let link = MCPClient.cursor.configURL(home: home.url)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

        try await home.makeService().setEnabled(false, name: "a", client: .cursor)
        let linkType = try FileManager.default.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType
        #expect(linkType == .typeSymbolicLink)
        #expect(try jsonObject(Data(contentsOf: real))["keep"] as? Int == 1)
        #expect((try jsonObject(Data(contentsOf: real))["mcpServers"] as? [String: Any])?.isEmpty == true)
    }

    @Test("Invalid JSON or a non-object mcpServers is reported and never written",
          arguments: [#"{ "mcpServers": { "a": { "command": "x" }, }"#, #"{ "mcpServers": ["a"] }"#, "[1, 2]"])
    func refusesBadFiles(contents: String) async throws {
        let home = try TempHome()
        defer { home.remove() }
        let file = try home.write(contents, for: .cursor)
        let service = home.makeService()

        let snapshot = try #require(await service.loadSnapshots(projectRoot: nil).first)
        #expect(snapshot.errorMessage != nil)
        await #expect(throws: JSONConfigError.self) {
            try await service.setEnabled(false, name: "a", client: .cursor)
        }
        #expect(String(decoding: try home.read(.cursor), as: UTF8.self) == contents)
        #expect(!FileManager.default.fileExists(atPath: JSONConfigFile.backupURL(for: file).path))
    }

    @Test("Refuses to write if the file changed after it was read")
    func concurrentModification() throws {
        let home = try TempHome()
        defer { home.remove() }
        let file = try home.write(Self.claudeJSON, for: .claudeCode)
        var document = try JSONConfigFile.read(file)
        document.setServers([:])

        try Data(#"{"written":"by Claude Code"}"#.utf8).write(to: file)
        #expect(throws: JSONConfigError.modifiedConcurrently(path: file.path)) {
            try JSONConfigFile.write(document, backup: true)
        }
        #expect(try jsonObject(Data(contentsOf: file))["written"] as? String == "by Claude Code")
    }

    @Test("Missing mcpServers is created on restore; native disabled flags are honoured")
    func missingKeyAndNativeDisable() async throws {
        let home = try TempHome()
        defer { home.remove() }
        try home.write(#"{"mcpServers":{"w":{"command":"w","disabled":true}}}"#, for: .windsurf)
        try home.write(#"{"globalShortcut":"Cmd+Space"}"#, for: .claudeDesktop)
        let service = home.makeService()

        let windsurf = try #require(await service.loadSnapshots(projectRoot: nil).first { $0.client == .windsurf })
        #expect(windsurf.servers.first?.isEnabled == false)
        try await service.setEnabled(true, name: "w", client: .windsurf)
        let server = (try jsonObject(home.read(.windsurf))["mcpServers"] as? [String: Any])?["w"] as? [String: Any]
        #expect(server?["disabled"] == nil)
        #expect(server?["command"] as? String == "w")

        let desktop = try #require(await service.loadSnapshots(projectRoot: nil).first { $0.client == .claudeDesktop })
        #expect(desktop.servers.isEmpty && desktop.errorMessage == nil)
    }

    @Test("Only clients whose config exists are detected; project .mcp.json when a root is given")
    func detection() async throws {
        let home = try TempHome()
        defer { home.remove() }
        try home.write("{}", for: .cursor)
        let project = home.url.appendingPathComponent("shop").path
        try home.write(#"{"mcpServers":{"db":{"command":"db"}}}"#, for: .project(rootPath: project))
        let service = home.makeService()

        #expect(await service.detectedClients(projectRoot: nil) == [.cursor])
        #expect(await service.detectedClients(projectRoot: project) == [.project(rootPath: project), .cursor])
    }
}
