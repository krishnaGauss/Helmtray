import Foundation
import Observation

/// State and actions for the MCPs tab: client detection, per-server and cluster toggles.
@MainActor
@Observable
final class MCPViewModel {
    private(set) var snapshots: [MCPClientSnapshot] = []
    private(set) var clusters: [MCPCluster] = []
    private(set) var pendingIDs: Set<String> = []
    private(set) var hasLoaded = false
    /// When set, only this client's servers are listed.
    var clientFilter: MCPClient?
    /// Root of the active project, for its `.mcp.json` (wired to project switching in Phase 5).
    var projectRoot: String?

    @ObservationIgnored private let service: any MCPConfigServicing
    let feedback: BannerState

    init(service: any MCPConfigServicing = MCPConfigService(), bannerDuration: Duration = .seconds(4)) {
        self.service = service
        self.feedback = BannerState(duration: bannerDuration)
    }

    var banner: FeedbackBanner? { feedback.current }

    // MARK: Derived data

    var allEntries: [MCPServerEntry] { snapshots.flatMap(\.servers) }

    var totalCount: Int { allEntries.count }

    /// Snapshots narrowed by the client filter and search query (clients with no matches dropped,
    /// unless they carry an error worth showing).
    func visibleSnapshots(query: String) -> [MCPClientSnapshot] {
        snapshots
            .filter { clientFilter == nil || $0.client == clientFilter }
            .compactMap { snapshot in
                var copy = snapshot
                copy.servers = snapshot.servers.filter { $0.matches(query) }
                return copy.servers.isEmpty && copy.errorMessage == nil && !query.isEmpty ? nil : copy
            }
    }

    func isPending(_ entry: MCPServerEntry) -> Bool { pendingIDs.contains(entry.id) }

    func state(of cluster: MCPCluster) -> MCPCluster.State { cluster.state(in: allEntries) }

    func toggleClientFilter(_ client: MCPClient) {
        clientFilter = clientFilter == client ? nil : client
    }

    // MARK: Loading

    func refresh() async {
        snapshots = await service.loadSnapshots(projectRoot: projectRoot)
        if let clientFilter, !snapshots.contains(where: { $0.client == clientFilter }) {
            self.clientFilter = nil
        }
        do {
            clusters = try await service.loadClusters()
        } catch {
            show(.error, error.localizedDescription)
        }
        hasLoaded = true
    }

    // MARK: Toggling

    func setEnabled(_ enabled: Bool, entry: MCPServerEntry) async {
        guard !pendingIDs.contains(entry.id) else { return }
        pendingIDs.insert(entry.id)
        defer { pendingIDs.remove(entry.id) }
        do {
            let backup = try await service.setEnabled(enabled, name: entry.name, client: entry.client)
            var message = "\(entry.name) \(enabled ? "enabled" : "disabled") in \(entry.client.displayName) · \(entry.client.applyHint)"
            if let backup { message += "\nBackup saved: \(backup.lastPathComponent)" }
            show(.success, message)
        } catch {
            show(.error, error.localizedDescription)
        }
        await refresh()
    }

    /// Turns every member on (or off). A mixed cluster is switched on.
    func setCluster(_ cluster: MCPCluster, enabled: Bool) async {
        let members = allEntries.filter { cluster.serverIDs.contains($0.id) && $0.isEnabled != enabled }
        guard !members.isEmpty else { return }
        pendingIDs.formUnion(members.map(\.id))
        defer { pendingIDs.subtract(members.map(\.id)) }

        var failures: [String] = []
        for member in members {
            do {
                _ = try await service.setEnabled(enabled, name: member.name, client: member.client)
            } catch {
                failures.append("\(member.name): \(error.localizedDescription)")
            }
        }
        if failures.isEmpty {
            show(.success, "\(cluster.name) \(enabled ? "enabled" : "disabled") · \(members.count) server(s)")
        } else {
            show(.error, failures.joined(separator: "\n"))
        }
        await refresh()
    }

    // MARK: Cluster management

    func createCluster(named rawName: String) async {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        await updateClusters { $0.append(MCPCluster(name: name)) }
    }

    func deleteCluster(_ cluster: MCPCluster) async {
        await updateClusters { $0.removeAll { $0.id == cluster.id } }
    }

    func add(_ entry: MCPServerEntry, to cluster: MCPCluster) async {
        await updateClusters { clusters in
            guard let index = clusters.firstIndex(where: { $0.id == cluster.id }),
                  !clusters[index].serverIDs.contains(entry.id) else { return }
            clusters[index].serverIDs.append(entry.id)
        }
    }

    func remove(_ entry: MCPServerEntry, from cluster: MCPCluster) async {
        await updateClusters { clusters in
            guard let index = clusters.firstIndex(where: { $0.id == cluster.id }) else { return }
            clusters[index].serverIDs.removeAll { $0 == entry.id }
        }
    }

    func clusters(containing entry: MCPServerEntry) -> [MCPCluster] {
        clusters.filter { $0.serverIDs.contains(entry.id) }
    }

    private func updateClusters(_ mutate: (inout [MCPCluster]) -> Void) async {
        var updated = clusters
        mutate(&updated)
        guard updated != clusters else { return }
        do {
            try await service.saveClusters(updated)
            clusters = updated
        } catch {
            show(.error, error.localizedDescription)
        }
    }

    // MARK: Banner

    func show(_ kind: FeedbackBanner.Kind, _ message: String) {
        feedback.show(kind, message)
    }

    func dismissBanner() {
        feedback.dismiss()
    }
}
