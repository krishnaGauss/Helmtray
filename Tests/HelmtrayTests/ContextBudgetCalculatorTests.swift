import Foundation
import Testing
@testable import Helmtray

@Suite("Context budget calculator")
struct ContextBudgetCalculatorTests {
    typealias Calc = ContextBudgetCalculator

    @Test("Token ceiling: 10% for small windows, capped at 25K for large ones")
    func tokenCeilings() {
        #expect(Calc.tokenBudgetCeiling(contextWindow: 32_768) == 3_276)
        #expect(Calc.tokenBudgetCeiling(contextWindow: 200_000) == 20_000)
        #expect(Calc.tokenBudgetCeiling(contextWindow: 500_000) == 25_000)
        #expect(Calc.tokenBudgetCeiling(contextWindow: 1_000_000) == 25_000)
        #expect(Calc.tokenBudgetCeiling(contextWindow: 1_050_000) == 25_000)
    }

    @Test("32K local model: 10% guardrail drives severity and the >10% ctx pill")
    func localModel() {
        let window = 32_768
        let green = Calc.snapshot(activeTools: 5, activeTokens: 1_500, savedTokens: 0, contextWindow: window)
        #expect(green.severity == .green)
        #expect(green.warningLabel == nil)
        #expect(abs(green.fillRatio - 1_500.0 / 3_276.0) < 1e-9)

        let amber = Calc.snapshot(activeTools: 5, activeTokens: 2_500, savedTokens: 0, contextWindow: window)
        #expect(amber.severity == .amber)

        let red = Calc.snapshot(activeTools: 12, activeTokens: 7_100, savedTokens: 900, contextWindow: window)
        #expect(red.severity == .red)
        #expect(red.fillRatio == 1.0)
        #expect(red.warningLabel == ">10% ctx")
        #expect(red.savedTokens == 900)
        #expect(abs(red.windowPercent - 7_100.0 / 32_768.0 * 100) < 1e-9)
    }

    @Test("200K model: 20K token ceiling")
    func midModel() {
        let window = 200_000
        let under = Calc.snapshot(activeTools: 20, activeTokens: 12_000, savedTokens: 0, contextWindow: window)
        #expect(under.tokenBudgetCeiling == 20_000)
        #expect(abs(under.fillRatio - 0.6) < 1e-9) // tokens 0.60 vs tools 0.50
        #expect(under.severity == .green)

        let over = Calc.snapshot(activeTools: 20, activeTokens: 21_000, savedTokens: 0, contextWindow: window)
        #expect(over.severity == .red)
        #expect(over.warningLabel == ">10% ctx")
    }

    @Test("1M cloud model: 25K cap keeps the meter honest even far below 10% of the window")
    func cloudModel() {
        let window = 1_000_000
        let snapshot = Calc.snapshot(activeTools: 30, activeTokens: 26_000, savedTokens: 0, contextWindow: window)
        #expect(snapshot.tokenBudgetCeiling == 25_000)
        #expect(snapshot.severity == .red)
        #expect(snapshot.warningLabel == "High load") // over the cap, but only 2.6% of the window
        #expect(abs(snapshot.windowPercent - 2.6) < 1e-9)

        let amber = Calc.snapshot(activeTools: 10, activeTokens: 17_000, savedTokens: 0, contextWindow: window)
        #expect(amber.severity == .amber)
        #expect(amber.warningLabel == "Near limit")
    }

    @Test("40-tool ceiling applies whatever the window")
    func toolCeiling() {
        let window = 1_000_000
        let atForty = Calc.snapshot(activeTools: 40, activeTokens: 1_000, savedTokens: 0, contextWindow: window)
        #expect(atForty.severity == .red)
        #expect(atForty.warningLabel == "High load")

        let overForty = Calc.snapshot(activeTools: 58, activeTokens: 15_100, savedTokens: 0, contextWindow: window)
        #expect(overForty.severity == .red)
        #expect(overForty.warningLabel == ">40 tools")
        #expect(overForty.statsLabel == "58 tools · ~15.1k tok")

        let amber = Calc.snapshot(activeTools: 26, activeTokens: 1_000, savedTokens: 0, contextWindow: window)
        #expect(abs(amber.fillRatio - 0.65) < 1e-9)
        #expect(amber.severity == .amber)
    }

    @Test("Degenerate inputs never divide by zero")
    func degenerate() {
        let snapshot = Calc.snapshot(activeTools: 0, activeTokens: 0, savedTokens: 0, contextWindow: 0)
        #expect(snapshot.fillRatio == 0)
        #expect(snapshot.severity == .green)
    }

    @Test("Trim plan drops heaviest servers until under the guardrail")
    func trimPlan() {
        let loads: [Calc.Load] = [
            .init(id: "a", tools: 20, tokens: 7_100),
            .init(id: "b", tools: 25, tokens: 3_900),
            .init(id: "c", tools: 10, tokens: 15_000),
            .init(id: "d", tools: 3, tokens: 500),
        ]
        // 58 tools, 26.5K tokens on a 1M window: over both ceilings.
        #expect(Calc.trimPlan(active: loads, contextWindow: 1_000_000) == ["c", "a"])
        #expect(Calc.trimPlan(active: Array(loads.prefix(1)), contextWindow: 1_000_000).isEmpty)
    }

    @Test("Token formatting")
    func formatting() {
        #expect(ContextBudgetSnapshot.formatTokens(980) == "~980 tok")
        #expect(ContextBudgetSnapshot.formatTokens(3_900) == "~3.9k tok")
        #expect(ContextBudgetSnapshot.formatTokens(152_400) == "~152k tok")
        #expect(AIModelProfile.formatContext(4_096) == "4K")
        #expect(AIModelProfile.formatContext(32_768) == "32K")
        #expect(AIModelProfile.formatContext(200_000) == "200K")
        #expect(AIModelProfile.formatContext(1_048_576) == "1M")
        #expect(AIModelProfile.formatContext(1_050_000) == "1.05M")
    }
}
