import Foundation

/// Computed context-budget totals for the active MCP servers against one model.
struct ContextBudgetSnapshot: Equatable, Sendable {
    enum Severity: Equatable, Sendable {
        case green, amber, red
    }

    let activeTools: Int
    let activeTokens: Int
    /// Tokens no longer loaded because their servers are switched off.
    let savedTokens: Int
    let tokenBudgetCeiling: Int
    let toolCountCeiling: Int
    /// `min(1, max(tokenRatio, toolRatio))`.
    let fillRatio: Double
    /// Active tokens as a percentage of the full model window.
    let windowPercent: Double
    let severity: Severity
    /// Compact pill text (`>40 tools`, `>10% ctx`, `High load`, `Near limit`); `nil` while green.
    let warningLabel: String?

    /// `58 tools · ~15.1k tok`
    var statsLabel: String {
        "\(activeTools) tool\(activeTools == 1 ? "" : "s") · \(Self.formatTokens(activeTokens))"
    }

    /// `980` → `~980 tok`, `15_100` → `~15.1k tok`, `152_000` → `~152k tok`.
    static func formatTokens(_ tokens: Int) -> String {
        switch tokens {
        case ..<1000: "~\(tokens) tok"
        case ..<100_000: "~\(String(format: "%.1f", Double(tokens) / 1000))k tok"
        default: "~\(Int((Double(tokens) / 1000).rounded()))k tok"
        }
    }
}
