import Foundation

/// Pure dual-guardrail math for the MCP context budget.
///
/// Two ceilings keep the meter meaningful for both 32K local and 1M cloud windows:
/// - tokens: `min(10% of the window, 25_000)` — so a huge window can't hide schema bloat;
/// - tools: `40` — beyond that, tool selection quality drops regardless of window size.
/// The fill ratio is whichever ceiling is closer to being hit.
enum ContextBudgetCalculator {
    static let windowFraction = 0.10
    static let tokenCap = 25_000
    static let toolCountCeiling = 40
    static let amberThreshold = 0.65

    /// One unique server's measured footprint, for trimming.
    struct Load: Equatable, Sendable {
        let id: String
        let tools: Int
        let tokens: Int
    }

    static func tokenBudgetCeiling(contextWindow: Int) -> Int {
        min(Int(Double(contextWindow) * windowFraction), tokenCap)
    }

    static func fillRatio(activeTools: Int, activeTokens: Int, contextWindow: Int) -> Double {
        let tokenRatio = Double(activeTokens) / Double(max(1, tokenBudgetCeiling(contextWindow: contextWindow)))
        let toolRatio = Double(activeTools) / Double(toolCountCeiling)
        return min(1.0, max(tokenRatio, toolRatio))
    }

    static func severity(fillRatio: Double) -> ContextBudgetSnapshot.Severity {
        if fillRatio >= 1.0 { return .red }
        return fillRatio >= amberThreshold ? .amber : .green
    }

    static func snapshot(
        activeTools: Int,
        activeTokens: Int,
        savedTokens: Int,
        contextWindow rawWindow: Int
    ) -> ContextBudgetSnapshot {
        let contextWindow = max(1, rawWindow)
        let ratio = fillRatio(activeTools: activeTools, activeTokens: activeTokens, contextWindow: contextWindow)
        let severity = severity(fillRatio: ratio)

        let warning: String? = switch severity {
        case .green: nil
        case .amber: "Near limit"
        case .red:
            if activeTools > toolCountCeiling {
                ">\(toolCountCeiling) tools"
            } else if activeTokens > Int(Double(contextWindow) * windowFraction) {
                ">10% ctx"
            } else {
                "High load"
            }
        }

        return ContextBudgetSnapshot(
            activeTools: activeTools,
            activeTokens: activeTokens,
            savedTokens: savedTokens,
            tokenBudgetCeiling: tokenBudgetCeiling(contextWindow: contextWindow),
            toolCountCeiling: toolCountCeiling,
            fillRatio: ratio,
            windowPercent: Double(activeTokens) / Double(contextWindow) * 100.0,
            severity: severity,
            warningLabel: warning
        )
    }

    /// Heaviest-first servers to switch off until the load is back under the guardrail (`fillRatio < 1`).
    /// Empty when already under it.
    static func trimPlan(active: [Load], contextWindow: Int) -> [String] {
        var tools = active.reduce(0) { $0 + $1.tools }
        var tokens = active.reduce(0) { $0 + $1.tokens }
        var plan: [String] = []
        let heaviestFirst = active.sorted { ($0.tokens, $0.tools, $1.id) > ($1.tokens, $1.tools, $0.id) }
        for load in heaviestFirst {
            guard fillRatio(activeTools: tools, activeTokens: tokens, contextWindow: contextWindow) >= 1.0 else { break }
            plan.append(load.id)
            tools -= load.tools
            tokens -= load.tokens
        }
        return plan
    }
}
