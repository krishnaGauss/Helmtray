import Foundation

/// Read-only context-budget derivations for the MCPs tab.
///
/// Scope: the client filter if one is set, otherwise every detected client. A server configured in several
/// clients (same `command` + `args` + `url`) counts once.
extension MCPViewModel {
    // MARK: Models

    var availableModels: [AIModelProfile] { cloudModels + localModels }

    var defaultModel: AIModelProfile {
        cloudModels.first { $0.id == ModelCatalogService.defaultModelID }
            ?? localModels.first
            ?? cloudModels.first
            ?? ModelCatalogService.fallbackModels[0]
    }

    /// The saved choice if it still exists (a local model may have been unloaded), else the default.
    var selectedModel: AIModelProfile {
        if let selectedModelID {
            if let model = availableModels.first(where: { $0.id == selectedModelID }) { return model }
            if let custom = AIModelProfile.custom(id: selectedModelID) { return custom }
        }
        return defaultModel
    }

    // MARK: Metrics

    func metric(for entry: MCPServerEntry) -> MCPProbeMetric? {
        targets[entry.id].flatMap { metrics[$0.configHash] }
    }

    /// Measured tokens, or `nil` when not probed / unavailable.
    func measuredTokens(of entry: MCPServerEntry) -> Int? {
        metric(for: entry).flatMap { $0.isAvailable ? $0.estimatedTokens : nil }
    }

    var scopedEntries: [MCPServerEntry] {
        allEntries.filter { clientFilter == nil || $0.client == clientFilter }
    }

    /// Unique enabled configs in scope, with their metric when one is available.
    private var activeConfigs: [(hash: String, metric: MCPProbeMetric?)] {
        var seen = Set<String>()
        var result: [(hash: String, metric: MCPProbeMetric?)] = []
        for entry in scopedEntries where entry.isEnabled {
            guard let hash = targets[entry.id]?.configHash, seen.insert(hash).inserted else { continue }
            result.append((hash, metrics[hash].flatMap { $0.isAvailable ? $0 : nil }))
        }
        return result
    }

    var activeLoads: [ContextBudgetCalculator.Load] {
        activeConfigs.compactMap { config in
            config.metric.map { .init(id: config.hash, tools: $0.toolCount, tokens: $0.estimatedTokens) }
        }
    }

    /// Enabled servers whose footprint isn't known (not probed yet, probing, or unavailable).
    var unmeasuredActiveCount: Int { activeConfigs.filter { $0.metric == nil }.count }

    /// Measured tokens of switched-off configs that aren't also enabled elsewhere in scope.
    var savedTokens: Int {
        let active = Set(activeConfigs.map(\.hash))
        var seen = Set<String>()
        return scopedEntries.filter { !$0.isEnabled }.reduce(0) { total, entry in
            guard let hash = targets[entry.id]?.configHash, !active.contains(hash), seen.insert(hash).inserted,
                  let metric = metrics[hash], metric.isAvailable else { return total }
            return total + metric.estimatedTokens
        }
    }

    /// Clients in scope whose config currently has servers switched off by Helmtray.
    var syncedClientCount: Int {
        Set(scopedEntries.filter { !$0.isEnabled }.map(\.client.id)).count
    }

    var budget: ContextBudgetSnapshot {
        let loads = activeLoads
        return ContextBudgetCalculator.snapshot(
            activeTools: loads.reduce(0) { $0 + $1.tools },
            activeTokens: loads.reduce(0) { $0 + $1.tokens },
            savedTokens: savedTokens,
            contextWindow: selectedModel.contextWindow
        )
    }

    /// Config hashes Trim Unused would switch off.
    var trimPlan: [String] {
        ContextBudgetCalculator.trimPlan(active: activeLoads, contextWindow: selectedModel.contextWindow)
    }

    var canTrim: Bool { pendingIDs.isEmpty && !trimPlan.isEmpty }

    var canUndoTrim: Bool {
        pendingIDs.isEmpty && allEntries.contains { lastTrimmedIDs.contains($0.id) && !$0.isEnabled }
    }

    // MARK: Ordering

    /// Enabled servers heaviest-first (unmeasured after measured, then by name), then disabled ones the same way.
    func displayOrder(_ servers: [MCPServerEntry]) -> [MCPServerEntry] {
        servers.sorted { lhs, rhs in
            if lhs.isEnabled != rhs.isEnabled { return lhs.isEnabled }
            let left = measuredTokens(of: lhs) ?? -1
            let right = measuredTokens(of: rhs) ?? -1
            if left != right { return left > right }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}

extension MCPClient {
    var isProject: Bool {
        if case .project = self { return true }
        return false
    }
}
