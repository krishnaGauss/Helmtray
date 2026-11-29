import Foundation
import Observation

/// State and actions for the MCPs tab: client detection, per-server and cluster toggles, and the
/// context-budget meter (probe queue, model picker, Trim Unused). Budget math lives in `MCPViewModel+Budget`.
@MainActor
@Observable
final class MCPViewModel {
    static let maxConcurrentProbes = 2

    private(set) var snapshots: [MCPClientSnapshot] = []
    private(set) var clusters: [MCPCluster] = []
    private(set) var pendingIDs: Set<String> = []
    private(set) var hasLoaded = false
    /// When set, only this client's servers are listed (and measured).
    var clientFilter: MCPClient?
    /// Root of the active project, for its `.mcp.json` and the per-project model choice.
    var projectRoot: String?

    // Budget state
    private(set) var cloudModels: [AIModelProfile] = []
    private(set) var localModels: [AIModelProfile] = []
    private(set) var selectedModelID: String?
    /// config hash → latest probe result.
    private(set) var metrics: [String: MCPProbeMetric] = [:]
    private(set) var probingHashes: Set<String> = []
    /// Entries switched off by the last Trim Unused, for one-click undo.
    private(set) var lastTrimmedIDs: [String] = []

    @ObservationIgnored private let service: any MCPConfigServicing
    @ObservationIgnored private let prober: any MCPTokenProbing
    @ObservationIgnored private let detector: any LocalLLMDetecting
    @ObservationIgnored private let catalog: any ModelCataloging
    @ObservationIgnored private let budgetStore: any MCPBudgetStoring
    @ObservationIgnored private let autoProbe: Bool
    /// entry id → probe target, rebuilt whenever `snapshots` changes.
    @ObservationIgnored private(set) var targets: [String: MCPProbeTarget] = [:]
    @ObservationIgnored private var probeQueue: [MCPProbeTarget] = []
    @ObservationIgnored private var probeWorker: Task<Void, Never>?
    @ObservationIgnored private var metricsLoaded = false
    let feedback: BannerState

    /// - Parameter autoProbe: probe unmeasured servers after each refresh. Project `.mcp.json` servers are
    ///   never auto-probed (that would run a cloned repo's commands); the manual refresh covers them.
    init(
        service: any MCPConfigServicing = MCPConfigService(),
        prober: any MCPTokenProbing = MCPTokenProbeService(),
        detector: any LocalLLMDetecting = LocalLLMDetectorService(),
        catalog: any ModelCataloging = ModelCatalogService(),
        budgetStore: any MCPBudgetStoring = MCPVaultStore.shared,
        autoProbe: Bool = true,
        bannerDuration: Duration = .seconds(4)
    ) {
        self.service = service
        self.prober = prober
        self.detector = detector
        self.catalog = catalog
        self.budgetStore = budgetStore
        self.autoProbe = autoProbe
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
                copy.servers = displayOrder(snapshot.servers.filter { $0.matches(query) })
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
        let service = service
        let detector = detector
        let root = projectRoot
        async let loadedSnapshots = service.loadSnapshots(projectRoot: root)
        async let detectedModels = detector.detectLoadedModels()

        snapshots = await loadedSnapshots
        rebuildTargets()
        if let clientFilter, !snapshots.contains(where: { $0.client == clientFilter }) {
            self.clientFilter = nil
        }
        do {
            clusters = try await service.loadClusters()
        } catch {
            show(.error, error.localizedDescription)
        }
        hasLoaded = true

        cloudModels = catalog.cloudModels()
        localModels = await detectedModels
        if !metricsLoaded, let stored = try? await budgetStore.probeMetrics() {
            metrics.merge(stored) { current, _ in current } // anything probed meanwhile is newer
            metricsLoaded = true
        }
        selectedModelID = try? await budgetStore.selectedModelID(projectKey: projectKey)
        if autoProbe { enqueueProbes(force: false) }
    }

    private func rebuildTargets() {
        var rebuilt: [String: MCPProbeTarget] = [:]
        for entry in allEntries {
            let workingDirectory: String? = if case let .project(root) = entry.client { root } else { nil }
            rebuilt[entry.id] = MCPProbeTarget(entry: entry, workingDirectory: workingDirectory)
        }
        targets = rebuilt
    }

    // MARK: Probing

    func isProbing(_ entry: MCPServerEntry) -> Bool {
        targets[entry.id].map { probingHashes.contains($0.configHash) } ?? false
    }

    var isProbingAny: Bool { !probingHashes.isEmpty || !probeQueue.isEmpty }

    /// Manual refresh: re-detects local models and re-probes every server, project servers included.
    func refreshBudget() async {
        enqueueProbes(force: true)
        localModels = await detector.detectLoadedModels()
    }

    /// Queues one probe per unique config. Automatic runs skip anything already measured (or failed)
    /// and anything that only appears in a project `.mcp.json`.
    private func enqueueProbes(force: Bool) {
        let globalHashes = Set(allEntries.filter { !$0.client.isProject }.compactMap { targets[$0.id]?.configHash })
        var queued = Set(probeQueue.map(\.configHash)).union(probingHashes)
        for entry in allEntries {
            guard let target = targets[entry.id], !queued.contains(target.configHash) else { continue }
            if !force {
                guard metrics[target.configHash] == nil, globalHashes.contains(target.configHash) else { continue }
            }
            queued.insert(target.configHash)
            probeQueue.append(target)
        }
        startProbeWorkerIfNeeded()
    }

    private func startProbeWorkerIfNeeded() {
        guard probeWorker == nil, !probeQueue.isEmpty else { return }
        probeWorker = Task { [weak self] in await self?.drainProbeQueue() }
    }

    /// Runs queued probes, at most `maxConcurrentProbes` at a time, off the main actor.
    private func drainProbeQueue() async {
        let prober = prober
        await withTaskGroup(of: MCPProbeMetric.self) { group in
            var running = 0
            while true {
                while running < Self.maxConcurrentProbes, !probeQueue.isEmpty {
                    let target = probeQueue.removeFirst()
                    probingHashes.insert(target.configHash)
                    group.addTask { await prober.probe(target) }
                    running += 1
                }
                guard let metric = await group.next() else { break }
                running -= 1
                metrics[metric.configHash] = metric
                probingHashes.remove(metric.configHash)
                try? await budgetStore.storeProbeMetric(metric)
            }
        }
        probeWorker = nil
        startProbeWorkerIfNeeded() // anything queued while the group was winding down
    }

    /// Waits until the probe queue is empty (tests and previews).
    func waitForProbes() async {
        while let worker = probeWorker {
            await worker.value
        }
    }

    // MARK: Model picker

    var projectKey: String { projectRoot ?? MCPVaultStore.globalProjectKey }

    func selectModel(_ model: AIModelProfile) async {
        selectedModelID = model.id
        do {
            try await budgetStore.setSelectedModelID(model.id, projectKey: projectKey)
        } catch {
            show(.error, error.localizedDescription)
        }
    }

    /// `Custom…` entry, in thousands of tokens (`128` → 128,000). Returns whether the value was accepted.
    @discardableResult
    func selectCustomContext(kiloTokens raw: String) async -> Bool {
        let digits = raw.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "k", with: "")
        guard let kilo = Double(digits), kilo >= 1, kilo <= 100_000 else { return false }
        await selectModel(.custom(contextWindow: Int(kilo * 1000)))
        return true
    }

    // MARK: Toggling

    func setEnabled(_ enabled: Bool, entry: MCPServerEntry) async {
        guard !pendingIDs.contains(entry.id) else { return }
        lastTrimmedIDs.removeAll { $0 == entry.id } // a manual toggle takes it out of the undo set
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
        let failures = await apply(enabled, to: members)
        if failures.isEmpty {
            show(.success, "\(cluster.name) \(enabled ? "enabled" : "disabled") · \(members.count) server(s)")
        } else {
            show(.error, failures.values.sorted().joined(separator: "\n"))
        }
        await refresh()
    }

    /// Switches each member, one config write at a time. Returns entry id → error message for failures.
    private func apply(_ enabled: Bool, to members: [MCPServerEntry]) async -> [String: String] {
        pendingIDs.formUnion(members.map(\.id))
        defer { pendingIDs.subtract(members.map(\.id)) }
        var failures: [String: String] = [:]
        for member in members {
            do {
                _ = try await service.setEnabled(enabled, name: member.name, client: member.client)
            } catch {
                failures[member.id] = "\(member.name): \(error.localizedDescription)"
            }
        }
        return failures
    }

    // MARK: Trim Unused

    /// Switches off the heaviest servers (by measured tokens) until the load is back under the guardrail.
    func trimUnused() async {
        let plan = Set(trimPlan)
        let members = scopedEntries.filter { entry in
            entry.isEnabled && targets[entry.id].map { plan.contains($0.configHash) } == true
        }
        guard !members.isEmpty, pendingIDs.isEmpty else { return }
        let before = budget.activeTokens
        let failures = await apply(false, to: members)
        let trimmed = members.filter { failures[$0.id] == nil }
        lastTrimmedIDs = trimmed.map(\.id)
        await refresh()

        if !failures.isEmpty {
            show(.error, failures.values.sorted().joined(separator: "\n"))
        } else {
            let hints = Set(trimmed.map(\.client.applyHint)).sorted().joined(separator: " · ")
            let saved = ContextBudgetSnapshot.formatTokens(max(0, before - budget.activeTokens))
            show(.success, "Trimmed \(trimmed.count) server\(trimmed.count == 1 ? "" : "s") · saved \(saved)\n\(hints)")
        }
    }

    /// Re-enables whatever the last Trim Unused switched off.
    func undoTrim() async {
        let members = allEntries.filter { lastTrimmedIDs.contains($0.id) && !$0.isEnabled }
        lastTrimmedIDs = []
        guard !members.isEmpty else { return }
        let failures = await apply(true, to: members)
        await refresh()
        if failures.isEmpty {
            show(.success, "Restored \(members.count) server\(members.count == 1 ? "" : "s")")
        } else {
            show(.error, failures.values.sorted().joined(separator: "\n"))
        }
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
