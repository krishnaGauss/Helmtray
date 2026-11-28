import SwiftUI

/// Worktrees for every known repository: discovered from running servers or added by the user.
struct WorktreesTabView: View {
    @Environment(AppState.self) private var appState

    private var viewModel: WorktreesViewModel { appState.worktrees }

    var body: some View {
        let query = appState.searchText
        let repos = viewModel.visibleRepos(query: query, projectRoot: appState.activeProjectRoot)

        VStack(spacing: 0) {
            if let banner = viewModel.feedback.current {
                BannerView(kind: banner.kind, message: banner.message) { viewModel.feedback.dismiss() }
            }
            if !viewModel.hasLoaded {
                ProgressView().controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if repos.isEmpty {
                emptyState(query: query)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(repos) { repo in
                            repoHeader(repo)
                            if let error = repo.errorMessage {
                                Label(error, systemImage: "exclamationmark.triangle.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 14)
                                    .padding(.bottom, 4)
                            }
                            ForEach(repo.worktrees) { worktree in
                                row(worktree)
                            }
                        }
                        addRepositoryButton
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: viewModel.feedback.current)
        .task { await appState.refreshWorktrees() }
    }

    private func row(_ worktree: GitWorktree) -> some View {
        let ports = WorktreesViewModel.linkedPorts(for: worktree, servers: appState.servers.servers)
        return WorktreeRowView(
            worktree: worktree,
            linkedPorts: ports,
            isPending: viewModel.isPending(worktree),
            onTerminal: { viewModel.openInTerminal(worktree) },
            onFinder: { viewModel.revealInFinder(worktree) },
            onRemove: { Task { await viewModel.remove(worktree, linkedPorts: ports) } }
        )
    }

    private func repoHeader(_ repo: WorktreeRepoSnapshot) -> some View {
        SectionHeader(systemImage: "arrow.triangle.branch", title: repo.name, detail: "\(repo.worktrees.count)")
            .contextMenu {
                if viewModel.isPinned(repo.repoRoot) {
                    Button("Remove from Helmtray") { Task { await viewModel.unpin(repo.repoRoot) } }
                } else {
                    Button("Keep in Helmtray") { viewModel.pin(repo.repoRoot) }
                }
            }
            .help(repo.repoRoot)
    }

    private var addRepositoryButton: some View {
        Button {
            Task { await appState.addRepositoryAndSelect() }
        } label: {
            Label("Add Repository…", systemImage: "plus")
                .font(.system(size: 11))
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func emptyState(query: String) -> some View {
        if query.isEmpty {
            VStack(spacing: 4) {
                EmptyStateView(
                    systemImage: AppTab.worktrees.systemImage,
                    title: "No repositories yet",
                    message: "Repos with running dev servers appear automatically, or add one."
                )
                addRepositoryButton
            }
        } else {
            EmptyStateView(systemImage: "magnifyingglass", title: "No matches", message: "Nothing matches “\(query)”.")
        }
    }
}
