import Foundation
import Testing
@testable import Helmtray

@MainActor
@Suite("MCP context budget view model")
struct MCPBudgetViewModelTests {
    /// figma 20 tools/7.1k, github 25/3.9k, linear 10/15k, slack 3/0.5k (off).
    static let table: [String: MCPToolsListing] = [
        "figma": .init(toolCount: 20, estimatedTokens: 7_100),
        "github": .init(toolCount: 25, estimatedTokens: 3_900),
        "linear": .init(toolCount: 10, estimatedTokens: 15_000),
        "slack": .init(toolCount: 3, estimatedTokens: 500),
    ]

    private func makeViewModel(
        enabled: [String: Bool] = ["cursor/figma": true, "cursor/github": true, "cursor/linear": true,
                                   "cursor/slack": false],
        clients: [String: MCPClient] = [:],
        store: FakeBudgetStore = FakeBudgetStore(),
        detector: FakeDetector = FakeDetector()
    ) async -> (MCPViewModel, FakeMCPService, FakeProber) {
        let service = FakeMCPService(enabled: enabled, clients: clients)
        let prober = FakeProber(Self.table)
        let viewModel = MCPViewModel.testing(service: service, prober: prober, detector: detector, store: store)
        await viewModel.refresh()
        await viewModel.waitForProbes()
        return (viewModel, service, prober)
    }

    @Test("Refresh probes each unique server once and totals the enabled ones")
    func totals() async {
        let (viewModel, _, prober) = await makeViewModel()
        #expect(prober.probedKeys.sorted() == ["figma", "github", "linear", "slack"])
        let budget = viewModel.budget
        #expect(budget.activeTools == 55)
        #expect(budget.activeTokens == 26_000)
        #expect(budget.savedTokens == 500)
        #expect(budget.severity == .red)
        #expect(budget.warningLabel == ">40 tools")
        #expect(viewModel.syncedClientCount == 1)

        // Cached metrics are not re-probed on the next refresh.
        await viewModel.refresh()
        await viewModel.waitForProbes()
        #expect(prober.probedKeys.count == 4)
    }

    @Test("Servers are listed heaviest-first, disabled ones last")
    func ordering() async {
        let (viewModel, _, _) = await makeViewModel()
        #expect(viewModel.visibleSnapshots(query: "").first?.servers.map(\.name) == ["linear", "figma", "github", "slack"])
        let slack = viewModel.allEntries.first { $0.name == "slack" }!
        #expect(viewModel.metric(for: slack)?.toolCount == 3)
    }

    @Test("The same server in two clients counts once")
    func dedupe() async {
        let (viewModel, _, prober) = await makeViewModel(
            enabled: ["cursor/github": true, "claude-code/github": true],
            clients: ["claude-code/github": .claudeCode]
        )
        #expect(prober.probedKeys == ["github"])
        #expect(viewModel.budget.activeTools == 25)
        viewModel.toggleClientFilter(.claudeCode)
        #expect(viewModel.budget.activeTokens == 3_900)
    }

    @Test("Trim Unused switches off the heaviest servers until under the guardrail; Undo restores them")
    func trimAndUndo() async {
        let (viewModel, service, _) = await makeViewModel()
        #expect(viewModel.canTrim)
        await viewModel.trimUnused()
        #expect(service.calls.sorted() == ["off:figma", "off:linear"])
        #expect(viewModel.budget.severity != .red)
        #expect(viewModel.budget.savedTokens == 22_600)
        #expect(viewModel.canUndoTrim)
        #expect(viewModel.banner?.kind == .success)

        await viewModel.undoTrim()
        #expect(service.calls.suffix(2).sorted() == ["on:figma", "on:linear"])
        #expect(!viewModel.canUndoTrim)
        #expect(viewModel.budget.activeTokens == 26_000)
    }

    @Test("Model choice defaults to Sonnet 5.5 and persists per project")
    func modelSelection() async throws {
        let store = FakeBudgetStore()
        let local = AIModelProfile(id: "ollama:llama3.2", name: "Ollama · llama3.2 (32K)", provider: .ollama,
                                   contextWindow: 32_768)
        let (viewModel, _, _) = await makeViewModel(store: store, detector: FakeDetector(models: [local]))
        #expect(viewModel.selectedModel.id == "claude-sonnet-5-5")
        #expect(viewModel.availableModels.contains(local))

        await viewModel.selectModel(local)
        #expect(viewModel.selectedModel == local)
        #expect(viewModel.budget.tokenBudgetCeiling == 3_276)
        #expect(await store.selected[MCPVaultStore.globalProjectKey] == "ollama:llama3.2")

        viewModel.projectRoot = "/code/shop"
        await viewModel.refresh()
        #expect(viewModel.selectedModel.id == "claude-sonnet-5-5")
        #expect(await viewModel.selectCustomContext(kiloTokens: "128"))
        #expect(viewModel.selectedModel.contextWindow == 128_000)
        #expect(await store.selected["/code/shop"] == "custom:128000")
        #expect(await !viewModel.selectCustomContext(kiloTokens: "lots"))

        viewModel.projectRoot = nil
        await viewModel.refresh()
        #expect(viewModel.selectedModel == local)
    }

    @Test("A saved local model that is no longer loaded falls back to the default")
    func unloadedLocalModel() async {
        let store = FakeBudgetStore()
        try? await store.setSelectedModelID("lmstudio:gone", projectKey: MCPVaultStore.globalProjectKey)
        let (viewModel, _, _) = await makeViewModel(store: store)
        #expect(viewModel.selectedModel.id == "claude-sonnet-5-5")
    }

    @Test("Project .mcp.json servers are only probed on manual refresh")
    func projectServersNeedManualRefresh() async {
        let project = MCPClient.project(rootPath: "/code/shop")
        let (viewModel, _, prober) = await makeViewModel(
            enabled: ["cursor/figma": true, "\(project.id)/linear": true],
            clients: ["\(project.id)/linear": project]
        )
        #expect(prober.probedKeys == ["figma"])
        #expect(viewModel.unmeasuredActiveCount == 1)

        await viewModel.refreshBudget()
        await viewModel.waitForProbes()
        #expect(prober.probedKeys.sorted() == ["figma", "figma", "linear"])
        #expect(viewModel.unmeasuredActiveCount == 0)
    }

    @Test("Failed probes are cached as Unavailable and stored")
    func failures() async {
        let store = FakeBudgetStore()
        let (viewModel, _, _) = await makeViewModel(enabled: ["cursor/unknown": true], store: store)
        let entry = viewModel.allEntries[0]
        #expect(viewModel.metric(for: entry)?.probeError == "Unreachable")
        #expect(viewModel.measuredTokens(of: entry) == nil)
        #expect(viewModel.budget.activeTools == 0)
        #expect(await store.metrics.count == 1)
    }

    @Test("Stored metrics are reused at launch without probing")
    func storedMetrics() async {
        let hash = MCPProbeTarget.hash(command: "figma", arguments: [], url: "")
        let store = FakeBudgetStore(metrics: [hash: .success(configHash: hash, toolCount: 20, estimatedTokens: 7_100)])
        let (viewModel, _, prober) = await makeViewModel(enabled: ["cursor/figma": true], store: store)
        #expect(prober.probedKeys.isEmpty)
        #expect(viewModel.budget.activeTokens == 7_100)
    }
}
