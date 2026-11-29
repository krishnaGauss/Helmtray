import Foundation
import Testing
@testable import Helmtray

@Suite("Hook installer")
struct HookInstallerTests {
    let token = String(repeating: "ab", count: 32)

    private func makeHome() throws -> (URL, HookInstallerService) {
        let home = try TempHome().url
        let settings = home.appendingPathComponent(".claude/settings.json")
        return (settings, HookInstallerService(settingsURL: settings))
    }

    private let original = """
    {
      "model": "opus",
      "permissions": { "allow": ["Bash(swift test)"] },
      "hooks": {
        "PreToolUse": [ { "matcher": "Bash", "hooks": [ { "type": "command", "command": "~/bin/audit.sh" } ] } ],
        "Stop": [ { "hooks": [ { "type": "command", "command": "say done" } ] } ]
      },
      "statusLine": { "type": "command", "command": "~/bin/status" }
    }
    """

    @Test("Install keeps every unrelated key and user hook; uninstall restores the original")
    func losslessRoundTrip() async throws {
        let (settings, installer) = try makeHome()
        defer { try? FileManager.default.removeItem(at: settings.deletingLastPathComponent().deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(original.utf8).write(to: settings)

        #expect(await installer.status(port: 47821, token: token) == .notInstalled)
        try await installer.install(port: 47821, token: token)
        #expect(await installer.status(port: 47821, token: token) == .installed)

        let root = try jsonObject(Data(contentsOf: settings))
        #expect(root["model"] as? String == "opus")
        #expect(root["statusLine"] != nil)
        let hooks = try #require(root["hooks"] as? [String: Any])
        let preToolUse = try #require(hooks["PreToolUse"] as? [[String: Any]])
        #expect(preToolUse.count == 1, "user hook untouched")
        let stop = try #require(hooks["Stop"] as? [[String: Any]])
        #expect(stop.count == 2, "user Stop hook kept, Helmtray's appended")
        for event in HookInstallerService.events {
            let groups = try #require(hooks[event.rawValue] as? [[String: Any]])
            let entry = try #require((groups.last?["hooks"] as? [[String: Any]])?.first)
            #expect(entry["type"] as? String == "http")
            #expect(entry["url"] as? String == "http://127.0.0.1:47821/v1/hook")
            #expect((entry["headers"] as? [String: String])?["X-Helmtray-Token"] == token)
            #expect((entry["timeout"] as? Int) == (event == .sessionEnd ? 3 : 240))
        }

        // Backup holds the exact original bytes.
        let backup = settings.deletingLastPathComponent().appendingPathComponent("settings.json.helmtray.bak")
        #expect(try Data(contentsOf: backup) == Data(original.utf8))

        // Port change → outdated → reinstall replaces (never duplicates) entries.
        #expect(await installer.status(port: 47822, token: token) == .outdated)
        try await installer.install(port: 47822, token: token)
        #expect(await installer.status(port: 47822, token: token) == .installed)
        let reinstalled = try jsonObject(Data(contentsOf: settings))["hooks"] as? [String: Any]
        #expect((reinstalled?["PermissionRequest"] as? [Any])?.count == 1)
        #expect(try Data(contentsOf: backup) == Data(original.utf8), "backup written only before the first write")

        try await installer.uninstall()
        #expect(try jsonEqual(Data(contentsOf: settings), Data(original.utf8)))
        #expect(await installer.status(port: 47822, token: token) == .notInstalled)
    }

    @Test("Creates settings.json when missing; uninstall then drops the empty hooks object")
    func missingFile() async throws {
        let (settings, installer) = try makeHome()
        defer { try? FileManager.default.removeItem(at: settings.deletingLastPathComponent().deletingLastPathComponent()) }
        try await installer.install(port: 47830, token: token)
        #expect(await installer.status(port: 47830, token: token) == .installed)
        try await installer.uninstall()
        #expect(try jsonObject(Data(contentsOf: settings)).isEmpty)
    }

    @Test("Invalid settings.json is never overwritten")
    func invalidJSON() async throws {
        let (settings, installer) = try makeHome()
        defer { try? FileManager.default.removeItem(at: settings.deletingLastPathComponent().deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: settings)
        await #expect(throws: (any Error).self) { try await installer.install(port: 47821, token: token) }
        #expect(try String(contentsOf: settings, encoding: .utf8) == "{ not json")
        if case .error = await installer.status(port: 47821, token: token) {} else { Issue.record("expected error status") }
    }
}

@Suite("Risk rule store")
struct RiskRuleStoreTests {
    @Test("Missing file → empty rules; template is created once and parses")
    func template() async throws {
        let url = try TempHome().url.appendingPathComponent("Helmtray/risk-rules.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }
        let store = RiskRuleStore(fileURL: url)
        #expect(await store.rules() == .empty)
        try await store.ensureTemplate()
        let rules = await store.rules()
        #expect(rules.safeCommandPrefixes.contains("rm -rf dist"))
        #expect(rules.extraHighRiskPaths.contains("migrations/"))

        try Data(#"{"safeCommandPrefixes":["rm -rf out"]}"#.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)
        #expect(await store.rules() == RiskRuleSet(safeCommandPrefixes: ["rm -rf out"]))
        try await store.ensureTemplate()
        #expect(await store.rules().safeCommandPrefixes == ["rm -rf out"], "never overwrites user edits")
    }
}
