import SwiftUI

/// Detected client badges, user clusters, then every MCP server grouped by client.
struct MCPsTabView: View {
    @Environment(AppState.self) private var appState
    @State private var isAddingCluster = false
    @State private var newClusterName = ""
    @FocusState private var clusterFieldFocused: Bool

    private var viewModel: MCPViewModel { appState.mcps }

    var body: some View {
        VStack(spacing: 0) {
            if let banner = viewModel.banner {
                BannerView(kind: banner.kind, message: banner.message) { viewModel.dismissBanner() }
            }
            if !viewModel.hasLoaded {
                ProgressView().controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewModel.snapshots.isEmpty {
                EmptyStateView(
                    systemImage: AppTab.mcps.systemImage,
                    title: "No MCP clients found",
                    message: "Helmtray looks for Claude Desktop, Claude Code, Cursor and Windsurf configs."
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContextBudgetCardView(viewModel: viewModel)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        clientBadges
                        clustersSection
                        serversSection
                    }
                    .padding(.vertical, 6)
                }
                Divider()
                MCPSavingsFooterView(viewModel: viewModel)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: viewModel.banner)
        .task { await viewModel.refresh() }
    }

    // MARK: Client badges

    private var clientBadges: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(viewModel.snapshots) { snapshot in
                    ClientBadge(snapshot: snapshot, isSelected: viewModel.clientFilter == snapshot.client) {
                        viewModel.toggleClientFilter(snapshot.client)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
        }
    }

    // MARK: Clusters

    private var clustersSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                SectionHeader(systemImage: "square.stack.3d.up", title: "Clusters", detail: "\(viewModel.clusters.count)")
                Button {
                    isAddingCluster.toggle()
                    clusterFieldFocused = isAddingCluster
                } label: {
                    Image(systemName: isAddingCluster ? "xmark" : "plus")
                }
                .buttonStyle(.borderless)
                .padding(.top, 6)
                .padding(.trailing, 12)
                .help(isAddingCluster ? "Cancel" : "New cluster")
            }
            if isAddingCluster {
                TextField("Cluster name, then Return", text: $newClusterName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .focused($clusterFieldFocused)
                    .onSubmit(createCluster)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
            }
            ForEach(viewModel.clusters) { cluster in
                MCPClusterRowView(
                    cluster: cluster,
                    state: viewModel.state(of: cluster),
                    enabledCount: viewModel.allEntries.filter { cluster.serverIDs.contains($0.id) && $0.isEnabled }.count,
                    onToggle: { isOn in Task { await viewModel.setCluster(cluster, enabled: isOn) } },
                    onDelete: { Task { await viewModel.deleteCluster(cluster) } }
                )
            }
        }
    }

    private func createCluster() {
        let name = newClusterName
        newClusterName = ""
        isAddingCluster = false
        Task { await viewModel.createCluster(named: name) }
    }

    // MARK: Servers

    private var serversSection: some View {
        ForEach(viewModel.visibleSnapshots(query: appState.searchText)) { snapshot in
            SectionHeader(
                systemImage: snapshot.client.systemImage,
                title: snapshot.client.displayName,
                detail: "\(snapshot.servers.filter(\.isEnabled).count)/\(snapshot.servers.count)"
            )
            if let error = snapshot.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 4)
            } else if snapshot.servers.isEmpty {
                Text("No servers configured")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 4)
            }
            ForEach(snapshot.servers) { entry in
                MCPRowView(
                    entry: entry,
                    metric: viewModel.metric(for: entry),
                    isProbing: viewModel.isProbing(entry),
                    isPending: viewModel.isPending(entry),
                    clusters: viewModel.clusters,
                    onToggle: { isOn in Task { await viewModel.setEnabled(isOn, entry: entry) } },
                    onAdd: { cluster in Task { await viewModel.add(entry, to: cluster) } },
                    onRemove: { cluster in Task { await viewModel.remove(entry, from: cluster) } }
                )
            }
        }
    }
}

/// Capsule showing a detected client and its server count; click to filter.
private struct ClientBadge: View {
    let snapshot: MCPClientSnapshot
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: snapshot.errorMessage == nil ? snapshot.client.systemImage : "exclamationmark.triangle.fill")
                    .foregroundStyle(snapshot.errorMessage == nil ? Color.secondary : Color.orange)
                Text(snapshot.client.displayName)
                    .lineLimit(1)
                Text("\(snapshot.servers.count)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.25)) : AnyShapeStyle(.quaternary), in: Capsule())
        }
        .buttonStyle(.plain)
        .help(snapshot.errorMessage ?? snapshot.configPath)
    }
}

/// MCPs tab footer: live savings readout and Trim Unused / Undo Trim.
private struct MCPSavingsFooterView: View {
    let viewModel: MCPViewModel

    var body: some View {
        let budget = viewModel.budget
        HStack(spacing: 6) {
            if budget.savedTokens > 0 {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Saved \(ContextBudgetSnapshot.formatTokens(budget.savedTokens)) · \(clientsLabel)")
                    .lineLimit(1)
            } else if viewModel.syncedClientCount > 0 {
                Text("Servers off · not measured yet")
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            } else {
                Text("All servers on")
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if viewModel.canUndoTrim {
                Button("Undo Trim") { Task { await viewModel.undoTrim() } }
                    .help("Switch the servers Trim Unused turned off back on")
            } else {
                Button("Trim Unused") { Task { await viewModel.trimUnused() } }
                    .disabled(!viewModel.canTrim)
                    .help(trimHelp)
            }
        }
        .font(.system(size: 11).monospacedDigit())
        .foregroundStyle(.secondary)
        .controlSize(.small)
        .buttonStyle(.bordered)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var clientsLabel: String {
        let count = viewModel.syncedClientCount
        return "\(count) client\(count == 1 ? "" : "s") synced"
    }

    private var trimHelp: String {
        let count = viewModel.trimPlan.count
        guard count > 0 else { return "Load is under the guardrail; nothing to trim" }
        return "Switch off the \(count) heaviest server\(count == 1 ? "" : "s") to get back under the guardrail (undo with one click)"
    }
}
