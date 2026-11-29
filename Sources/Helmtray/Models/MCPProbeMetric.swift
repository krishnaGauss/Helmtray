import Foundation

/// Cached result of asking one MCP server for its `tools/list`, keyed by config hash.
struct MCPProbeMetric: Hashable, Sendable {
    let configHash: String
    let toolCount: Int
    /// `max(1, compactToolsJSON.count / 4)`.
    let estimatedTokens: Int
    let probedAt: Date
    /// Why the probe failed (missing auth/env, timeout, …); `nil` on success.
    let probeError: String?

    var isAvailable: Bool { probeError == nil }

    static func success(configHash: String, toolCount: Int, estimatedTokens: Int, at date: Date = Date()) -> Self {
        MCPProbeMetric(configHash: configHash, toolCount: toolCount, estimatedTokens: estimatedTokens,
                       probedAt: date, probeError: nil)
    }

    static func failure(configHash: String, error: String, at date: Date = Date()) -> Self {
        MCPProbeMetric(configHash: configHash, toolCount: 0, estimatedTokens: 0, probedAt: date, probeError: error)
    }

    // MARK: Vault encoding (plain JSON, like `MCPCluster`)

    var jsonObject: [String: Any] {
        var object: [String: Any] = [
            "configHash": configHash,
            "toolCount": toolCount,
            "estimatedTokens": estimatedTokens,
            "probedAt": probedAt.timeIntervalSince1970,
        ]
        if let probeError { object["probeError"] = probeError }
        return object
    }

    init(configHash: String, toolCount: Int, estimatedTokens: Int, probedAt: Date, probeError: String?) {
        self.configHash = configHash
        self.toolCount = toolCount
        self.estimatedTokens = estimatedTokens
        self.probedAt = probedAt
        self.probeError = probeError
    }

    init?(jsonObject: Any) {
        guard let dict = jsonObject as? [String: Any],
              let hash = dict["configHash"] as? String,
              let tools = dict["toolCount"] as? Int,
              let tokens = dict["estimatedTokens"] as? Int,
              let probedAt = dict["probedAt"] as? Double
        else { return nil }
        self.init(configHash: hash, toolCount: tools, estimatedTokens: tokens,
                  probedAt: Date(timeIntervalSince1970: probedAt), probeError: dict["probeError"] as? String)
    }
}
