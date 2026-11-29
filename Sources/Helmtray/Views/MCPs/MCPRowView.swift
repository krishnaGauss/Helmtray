import SwiftUI

/// One MCP server: name, measured footprint (`20 tools · ~7.1k tok`), transport badge and an enable switch.
/// Disabled servers stay in place, dimmed. Right-click to manage cluster membership.
struct MCPRowView: View {
    let entry: MCPServerEntry
    let metric: MCPProbeMetric?
    let isProbing: Bool
    let isPending: Bool
    let clusters: [MCPCluster]
    let onToggle: @Sendable (Bool) -> Void
    let onAdd: (MCPCluster) -> Void
    let onRemove: (MCPCluster) -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(entry.isEnabled ? .primary : .secondary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if isProbing {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.6)
                            .frame(width: 10, height: 10)
                    }
                    Text(subtitle)
                        .font(.system(size: 10, design: .monospaced).monospacedDigit())
                        .foregroundStyle(metric?.isAvailable == false ? AnyShapeStyle(Color.orange.opacity(0.85)) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                }
            }
            .opacity(entry.isEnabled ? 1 : 0.55)
            Spacer(minLength: 4)
            TransportBadge(transport: entry.transport)
                .opacity(entry.isEnabled ? 1 : 0.55)
            toggle
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.primary.opacity(isHovering ? 0.06 : 0))
                .padding(.horizontal, 6)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) { isHovering = hovering }
        }
        .help(tooltip)
        .contextMenu { clusterMenu }
    }

    /// `20 tools · ~7.1k tok`, `Probing…`, `Not probed` or `Unavailable`, plus ` · Off` when disabled.
    private var subtitle: String {
        let base: String
        if let metric, metric.isAvailable {
            base = "\(metric.toolCount) tool\(metric.toolCount == 1 ? "" : "s") · \(ContextBudgetSnapshot.formatTokens(metric.estimatedTokens))"
        } else if isProbing {
            base = "Probing…"
        } else if metric != nil {
            base = "Unavailable"
        } else {
            base = "Not probed"
        }
        return entry.isEnabled ? base : "\(base) · Off"
    }

    private var tooltip: String {
        var lines = [entry.summary.isEmpty ? entry.name : entry.summary]
        if let metric {
            if let error = metric.probeError { lines.append("Unavailable: \(error)") }
            lines.append("Measured \(metric.probedAt.formatted(.relative(presentation: .named)))")
        } else if entry.client.isProject {
            lines.append("Project servers are measured only when you press refresh in the Context Budget card")
        }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder
    private var toggle: some View {
        if isPending {
            ProgressView().controlSize(.small).frame(width: 32)
        } else {
            Toggle("Enabled", isOn: Binding(get: { entry.isEnabled }, set: onToggle))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
        }
    }

    @ViewBuilder
    private var clusterMenu: some View {
        if clusters.isEmpty {
            Text("Create a cluster to group servers")
        } else {
            ForEach(clusters) { cluster in
                if cluster.serverIDs.contains(entry.id) {
                    Button("Remove from \(cluster.name)") { onRemove(cluster) }
                } else {
                    Button("Add to \(cluster.name)") { onAdd(cluster) }
                }
            }
        }
    }
}

/// Small `stdio` / `http` / `sse` capsule.
struct TransportBadge: View {
    let transport: MCPServerEntry.Transport

    var body: some View {
        Text(transport.label)
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .foregroundStyle(transport == .stdio ? Color.secondary : Color.blue)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                Capsule().strokeBorder(transport == .stdio ? Color.secondary.opacity(0.4) : Color.blue.opacity(0.5))
            )
    }
}

/// A cluster: toggles all member servers at once.
struct MCPClusterRowView: View {
    let cluster: MCPCluster
    let state: MCPCluster.State
    let enabledCount: Int
    let onToggle: @Sendable (Bool) -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up")
                .foregroundStyle(.secondary)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(cluster.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Toggle("Enabled", isOn: Binding(get: { state == .on }, set: onToggle))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .disabled(state == .empty)
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Delete Cluster", role: .destructive, action: onDelete)
        }
    }

    private var detail: String {
        switch state {
        case .empty: "No servers · right-click a server to add it"
        case .mixed: "\(enabledCount) of \(cluster.serverIDs.count) on"
        case .on, .off: "\(cluster.serverIDs.count) server\(cluster.serverIDs.count == 1 ? "" : "s")"
        }
    }
}
