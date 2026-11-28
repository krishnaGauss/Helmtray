import SwiftUI

/// One worktree: branch, dirty dot, linked `:port` pill; Terminal / Finder / Prune on hover.
/// Clean trees need a second click on Prune; dirty ones go to a confirmation alert.
struct WorktreeRowView: View {
    let worktree: GitWorktree
    let linkedPorts: [Int]
    let isPending: Bool
    let onTerminal: () -> Void
    let onFinder: () -> Void
    let onRemove: () -> Void

    @State private var isHovering = false
    @State private var isConfirming = false
    @State private var revertTask: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 10) {
            statusDot
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(worktree.displayBranch)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if worktree.isMain { Tag(text: "main") }
                    if worktree.isLocked { Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(.secondary) }
                    if worktree.isPrunable { Tag(text: "missing", tint: .orange) }
                }
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            trailing
            if !linkedPorts.isEmpty { PortPillView(ports: linkedPorts) }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.primary.opacity(isHovering ? 0.06 : 0))
                .padding(.horizontal, 6)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) { isHovering = hovering }
            if !hovering { cancelConfirmation() }
        }
        .help(worktree.path)
    }

    private var statusDot: some View {
        Circle()
            .fill(dotColor)
            .frame(width: 7, height: 7)
            .help(dotHelp)
    }

    private var dotColor: Color {
        switch worktree.isDirty {
        case true?: .orange
        case false?: .green.opacity(0.7)
        case nil: .secondary.opacity(0.4)
        }
    }

    private var dotHelp: String {
        switch worktree.isDirty {
        case true?: "\(worktree.changedFileCount) uncommitted change(s)"
        case false?: "Clean"
        case nil: "Status unknown"
        }
    }

    private var subtitle: String {
        var parts = [worktree.name]
        if let head = worktree.shortHead, worktree.branch != nil { parts.append(head) }
        if worktree.isDirty == true { parts.append("\(worktree.changedFileCount) changed") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var trailing: some View {
        if isPending {
            ProgressView().controlSize(.small)
        } else if isConfirming {
            Button("Remove?", role: .destructive) {
                cancelConfirmation()
                onRemove()
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .controlSize(.small)
        } else if isHovering {
            HStack(spacing: 2) {
                if !worktree.isPrunable {
                    RowActionButton(systemImage: "terminal", help: "Open in Terminal", action: onTerminal)
                    RowActionButton(systemImage: "folder", help: "Reveal in Finder", action: onFinder)
                }
                if worktree.canRemove {
                    RowActionButton(systemImage: "trash", help: removeHelp, tint: .red, action: pruneTapped)
                }
            }
            .transition(.opacity)
        }
    }

    private var removeHelp: String {
        worktree.isPrunable ? "Prune stale worktree entry" : "Remove worktree (branch is kept)"
    }

    private func pruneTapped() {
        // Dirty / unknown / server-backed trees get a native alert from the view model instead.
        if worktree.isPrunable || worktree.needsForceToRemove || !linkedPorts.isEmpty {
            onRemove()
            return
        }
        isConfirming = true
        revertTask?.cancel()
        revertTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { isConfirming = false }
        }
    }

    private func cancelConfirmation() {
        revertTask?.cancel()
        isConfirming = false
    }
}

/// Tiny rounded label, e.g. `main`.
private struct Tag: View {
    let text: String
    var tint: Color = .secondary

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 3))
    }
}
