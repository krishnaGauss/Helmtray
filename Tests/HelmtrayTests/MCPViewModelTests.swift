import Foundation
import os
import Testing
@testable import Helmtray

/// In-memory MCP service: tracks enabled state per entry id.
final class FakeMCPService: MCPConfigServicing {
    private struct State {
        var enabled: [String: Bool]
        var clusters: [MCPCluster] = []
        var calls: [String] = []
        var failing: Set<String> = []
    }

    private let state: OSAllocatedUnfairLock<State>

    private let clients: [String: MCPClient]

    /// - Parameter clients: entry id → client, for ids not under `cursor/`.
    init(enabled: [String: Bool], failing: Set<String> = [], clients: [String: MCPClient] = [:]) {
        state = OSAllocatedUnfairLock(initialState: State(enabled: enabled, failing: failing))
        self.clients = clients
    }

    var calls: [String] { state.withLock { $0.calls } }

    func loadSnapshots(projectRoot: String?) async -> [MCPClientSnapshot] {
        let enabled = state.withLock { $0.enabled }
        let entries = enabled.keys.sorted().map { id in
            let name = String(id.split(separator: "/").last!)
            // The stdio command is the server name, so the fake prober can look it up.
            return MCPServerEntry(name: name, client: clients[id] ?? .cursor, transport: .stdio, summary: name,
                                  rawConfig: Data(#"{"command":"\#(name)"}"#.utf8), isEnabled: enabled[id]!)
        }
        let byClient = Dictionary(grouping: entries, by: \.client)
        return byClient.keys.sorted { $0.id < $1.id }.map { client in
            MCPClientSnapshot(client: client, configPath: "/tmp/\(client.id).json", servers: byClient[client]!)
        }
    }

    func setEnabled(_ enabled: Bool, name: String, client: MCPClient) async throws -> URL? {
        let id = MCPServerEntry.makeID(client: client, name: name)
        return try state.withLock { state in
            state.calls.append("\(enabled ? "on" : "off"):\(name)")
            if state.failing.contains(name) { throw JSONConfigError.serverNotFound(name: name) }
            state.enabled[id] = enabled
            return nil
        }
    }

    func loadClusters() async throws -> [MCPCluster] { state.withLock { $0.clusters } }

    func saveClusters(_ clusters: [MCPCluster]) async throws { state.withLock { $0.clusters = clusters } }
}

@MainActor
@Suite("MCP view model")
struct MCPViewModelTests {
    private func makeViewModel(failing: Set<String> = []) async -> (MCPViewModel, FakeMCPService) {
        let service = FakeMCPService(
            enabled: ["cursor/figma": true, "cursor/github": false, "cursor/linear": true],
            failing: failing
        )
        let viewModel = MCPViewModel.testing(service: service, bannerDuration: .milliseconds(50))
        await viewModel.refresh()
        return (viewModel, service)
    }

    @Test("Cluster state reflects members: empty, mixed, on, off")
    func clusterState() async {
        let (viewModel, _) = await makeViewModel()
        await viewModel.createCluster(named: "  Design  ")
        let cluster = viewModel.clusters[0]
        #expect(cluster.name == "Design")
        #expect(viewModel.state(of: cluster) == .empty)

        let figma = viewModel.allEntries.first { $0.name == "figma" }!
        let github = viewModel.allEntries.first { $0.name == "github" }!
        await viewModel.add(figma, to: cluster)
        await viewModel.add(github, to: viewModel.clusters[0])
        #expect(viewModel.state(of: viewModel.clusters[0]) == .mixed)

        await viewModel.setCluster(viewModel.clusters[0], enabled: true)
        #expect(viewModel.state(of: viewModel.clusters[0]) == .on)
        await viewModel.setCluster(viewModel.clusters[0], enabled: false)
        #expect(viewModel.state(of: viewModel.clusters[0]) == .off)
    }

    @Test("Cluster toggle only touches members whose state differs")
    func clusterTouchesOnlyChanged() async {
        let (viewModel, service) = await makeViewModel()
        await viewModel.createCluster(named: "All")
        for entry in viewModel.allEntries { await viewModel.add(entry, to: viewModel.clusters[0]) }

        await viewModel.setCluster(viewModel.clusters[0], enabled: true)
        #expect(service.calls == ["on:github"])
        #expect(viewModel.banner?.kind == .success)
    }

    @Test("Toggle shows a success banner with the client's apply hint")
    func toggleBanner() async {
        let (viewModel, _) = await makeViewModel()
        let figma = viewModel.allEntries.first { $0.name == "figma" }!
        await viewModel.setEnabled(false, entry: figma)
        #expect(viewModel.allEntries.first { $0.name == "figma" }?.isEnabled == false)
        #expect(viewModel.banner?.message.contains(MCPClient.cursor.applyHint) == true)
        #expect(viewModel.pendingIDs.isEmpty)
    }

    @Test("Failures surface as an error banner and leave state alone")
    func toggleFailure() async {
        let (viewModel, _) = await makeViewModel(failing: ["linear"])
        let linear = viewModel.allEntries.first { $0.name == "linear" }!
        await viewModel.setEnabled(false, entry: linear)
        #expect(viewModel.banner?.kind == .error)
        #expect(viewModel.allEntries.first { $0.name == "linear" }?.isEnabled == true)
    }

    @Test("Banner auto-dismisses")
    func bannerAutoDismiss() async throws {
        let (viewModel, _) = await makeViewModel()
        viewModel.show(.info, "hello")
        #expect(viewModel.banner != nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(viewModel.banner == nil)
    }

    @Test("Search and client filter narrow the list")
    func filtering() async {
        let (viewModel, _) = await makeViewModel()
        #expect(viewModel.visibleSnapshots(query: "git").first?.servers.map(\.name) == ["github"])
        #expect(viewModel.visibleSnapshots(query: "nothing-matches").isEmpty)
        viewModel.toggleClientFilter(.claudeDesktop)
        #expect(viewModel.visibleSnapshots(query: "").isEmpty)
        viewModel.toggleClientFilter(.claudeDesktop)
        #expect(viewModel.visibleSnapshots(query: "").count == 1)
    }
}
