import Foundation

/// Whether Claude Code's settings route hooks to this Helmtray bridge.
enum HookInstallStatus: Equatable, Sendable {
    case notInstalled
    /// Every event points at the current port with the current token.
    case installed
    /// Helmtray hooks exist but use another port/token, or some events are missing.
    case outdated
    case error(String)

    var isInstalled: Bool { self == .installed }
}

protocol HookInstalling: Sendable {
    func status(port: UInt16, token: String) async -> HookInstallStatus
    func install(port: UInt16, token: String) async throws
    func uninstall() async throws
}

/// Registers Helmtray's HTTP hooks in `~/.claude/settings.json` without disturbing anything else.
///
/// Every unrelated key and every user hook group is preserved; only hook entries pointing at
/// `http://127.0.0.1:<port>/v1/hook` with an `X-Helmtray-Token` header are ever touched. The original
/// file is copied to `settings.json.helmtray.bak` before Helmtray's first write, and writes are atomic
/// (see `JSONConfigFile`).
actor HookInstallerService: HookInstalling {
    static let events: [HookEvent] = [
        .permissionRequest, .preSkillShellCommand, .elicitation, .notification, .stop, .sessionEnd,
    ]
    /// `SessionEnd` must return fast; everything else may wait for the user.
    static func timeout(for event: HookEvent) -> Int {
        event == .sessionEnd ? 3 : HookBridgeServer.hookTimeoutSeconds
    }

    static var defaultSettingsURL: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/settings.json")
    }

    let settingsURL: URL

    init(settingsURL: URL = HookInstallerService.defaultSettingsURL) {
        self.settingsURL = settingsURL
    }

    static func hookURL(port: UInt16) -> String { "http://127.0.0.1:\(port)\(HookBridgeServer.hookPath)" }

    static func hookEntry(event: HookEvent, port: UInt16, token: String) -> [String: Any] {
        [
            "type": "http",
            "url": hookURL(port: port),
            "timeout": timeout(for: event),
            "headers": [HookBridgeServer.tokenHeader: token],
        ]
    }

    /// Helmtray's own entries: local HTTP hooks to `/v1/hook` carrying the token header.
    static func isHelmtrayEntry(_ entry: Any) -> Bool {
        guard let entry = entry as? [String: Any], entry["type"] as? String == "http",
              let url = entry["url"] as? String,
              url.hasPrefix("http://127.0.0.1:"), url.hasSuffix(HookBridgeServer.hookPath),
              let headers = entry["headers"] as? [String: Any]
        else { return false }
        return headers.keys.contains { $0.caseInsensitiveCompare(HookBridgeServer.tokenHeader) == .orderedSame }
    }

    // MARK: Status

    func status(port: UInt16, token: String) -> HookInstallStatus {
        guard FileManager.default.fileExists(atPath: settingsURL.path) else { return .notInstalled }
        let document: JSONConfigDocument
        do {
            document = try JSONConfigFile.read(settingsURL)
        } catch {
            return .error(error.localizedDescription)
        }
        let hooks = document.root["hooks"] as? [String: Any] ?? [:]
        var foundAny = false
        var allCurrent = true
        for event in Self.events {
            let entries = Self.helmtrayEntries(in: hooks[event.rawValue])
            foundAny = foundAny || !entries.isEmpty
            let current = entries.contains { entry in
                entry["url"] as? String == Self.hookURL(port: port)
                    && (entry["headers"] as? [String: Any])?[HookBridgeServer.tokenHeader] as? String == token
                    && (entry["timeout"] as? NSNumber)?.intValue == Self.timeout(for: event)
            }
            allCurrent = allCurrent && current && entries.count == 1
        }
        if !foundAny { return .notInstalled }
        return allCurrent ? .installed : .outdated
    }

    private static func helmtrayEntries(in groups: Any?) -> [[String: Any]] {
        (groups as? [Any] ?? []).flatMap { group -> [[String: Any]] in
            ((group as? [String: Any])?["hooks"] as? [Any] ?? []).filter(isHelmtrayEntry).compactMap { $0 as? [String: Any] }
        }
    }

    // MARK: Install / uninstall

    /// Replaces any older Helmtray entries with fresh ones for `port` + `token`.
    func install(port: UInt16, token: String) throws {
        try modify { root in
            var hooks = try Self.hooksObject(root)
            Self.removeHelmtrayEntries(from: &hooks)
            for event in Self.events {
                var groups = hooks[event.rawValue] as? [Any] ?? []
                groups.append(["hooks": [Self.hookEntry(event: event, port: port, token: token)]])
                hooks[event.rawValue] = groups
            }
            root["hooks"] = hooks
        }
    }

    func uninstall() throws {
        guard FileManager.default.fileExists(atPath: settingsURL.path) else { return }
        try modify { root in
            guard root["hooks"] != nil else { return }
            var hooks = try Self.hooksObject(root)
            guard Self.removeHelmtrayEntries(from: &hooks) else { return }
            if hooks.isEmpty { root["hooks"] = nil } else { root["hooks"] = hooks }
        }
    }

    private static func hooksObject(_ root: [String: Any]) throws -> [String: Any] {
        guard let value = root["hooks"] else { return [:] }
        guard let hooks = value as? [String: Any] else {
            throw JSONConfigError.invalidJSON(path: "settings.json", reason: "\"hooks\" isn't an object")
        }
        return hooks
    }

    /// Drops Helmtray entries; groups / event arrays emptied by that are dropped too (others untouched).
    /// - Returns: whether anything was removed.
    @discardableResult
    static func removeHelmtrayEntries(from hooks: inout [String: Any]) -> Bool {
        var removed = false
        for (event, value) in hooks {
            guard let groups = value as? [Any] else { continue }
            var kept: [Any] = []
            var changed = false
            for group in groups {
                guard var object = group as? [String: Any], let entries = object["hooks"] as? [Any] else {
                    kept.append(group)
                    continue
                }
                let remaining = entries.filter { !isHelmtrayEntry($0) }
                if remaining.count == entries.count {
                    kept.append(group)
                    continue
                }
                changed = true
                if !remaining.isEmpty {
                    object["hooks"] = remaining
                    kept.append(object)
                }
            }
            guard changed else { continue }
            removed = true
            if kept.isEmpty { hooks[event] = nil } else { hooks[event] = kept }
        }
        return removed
    }

    /// Read → mutate → atomic write, backing up the original before Helmtray's first ever write.
    private func modify(_ change: (inout [String: Any]) throws -> Void) throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: settingsURL.path) else {
            var root: [String: Any] = [:]
            try change(&root)
            try manager.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = try JSONSerialization.data(withJSONObject: root, options: JSONConfigFile.writeOptions)
            data.append(0x0A)
            try JSONConfigFile.atomicWrite(data, to: settingsURL, permissions: 0o644)
            return
        }

        var lastError: (any Error)?
        for _ in 0..<3 {
            var document = try JSONConfigFile.read(settingsURL)
            let before = document.root as NSDictionary
            try change(&document.root)
            guard (document.root as NSDictionary) != before else { return }
            let needsBackup = !manager.fileExists(atPath: JSONConfigFile.backupURL(for: document.url).path)
            do {
                try JSONConfigFile.write(document, backup: needsBackup)
                return
            } catch let error as JSONConfigError where error.isConcurrentModification {
                lastError = error // Claude Code wrote meanwhile: re-read and retry
            }
        }
        throw lastError ?? JSONConfigError.modifiedConcurrently(path: settingsURL.path)
    }
}
