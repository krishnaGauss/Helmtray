import Foundation
import Observation

/// State and actions for the Worktrees tab.
/// Repositories come from running dev servers (discovered) plus ones the user added (pinned).
@MainActor
@Observable
final class WorktreesViewModel {
    static let pinnedDefaultsKey = "pinnedRepositories"

    private(set) var repos: [WorktreeRepoSnapshot] = []
    private(set) var pinnedRoots: [String]
    private(set) var hasLoaded = false
    private(set) var pendingPaths: Set<String> = []
    let feedback = BannerState()

    @ObservationIgnored private var discoveredRoots: Set<String> = []
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private let service: any GitWorktreeServicing
    @ObservationIgnored private let system: any SystemActionsProviding
    @ObservationIgnored private let defaults: UserDefaults

    init(
        service: any GitWorktreeServicing = GitWorktreeService(),
        system: any SystemActionsProviding = SystemActions(),
        defaults: UserDefaults = .standard
    ) {
        self.service = service
        self.system = system
        self.defaults = defaults
        self.pinnedRoots = defaults.stringArray(forKey: Self.pinnedDefaultsKey) ?? []
    }

    // MARK: Derived data

    var totalCount: Int { count(in: nil) }

    func count(in projectRoot: String?) -> Int {
        repos.filter { projectRoot == nil || $0.repoRoot == projectRoot }.reduce(0) { $0 + $1.worktrees.count }
    }

    /// Repos narrowed by search and, when given, to a single project.
    func visibleRepos(query: String, projectRoot: String? = nil) -> [WorktreeRepoSnapshot] {
        repos.filter { projectRoot == nil || $0.repoRoot == projectRoot }.compactMap { repo in
            var copy = repo
            copy.worktrees = repo.worktrees.filter { $0.matches(query) }
            return copy.worktrees.isEmpty && !query.isEmpty ? nil : copy
        }
    }

    func isPending(_ worktree: GitWorktree) -> Bool { pendingPaths.contains(worktree.path) }

    func isPinned(_ repoRoot: String) -> Bool { pinnedRoots.contains(repoRoot) }

    /// Ports of dev servers whose working tree is exactly this worktree.
    static func linkedPorts(for worktree: GitWorktree, servers: [DevServer]) -> [Int] {
        servers
            .filter { $0.worktreeRoot == worktree.path }
            .flatMap(\.ports)
            .sorted()
    }

    // MARK: Loading

    /// - Parameter discovered: project roots of currently running dev servers. Repos seen once
    ///   stay listed for the rest of the session even after their server stops.
    func refresh(discovered: [String] = []) async {
        discoveredRoots.formUnion(discovered)
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let roots = Set(pinnedRoots).union(discoveredRoots).sorted {
            URL(fileURLWithPath: $0).lastPathComponent.localizedCaseInsensitiveCompare(
                URL(fileURLWithPath: $1).lastPathComponent
            ) == .orderedAscending
        }
        var snapshots: [WorktreeRepoSnapshot] = []
        for root in roots {
            do {
                snapshots.append(WorktreeRepoSnapshot(repoRoot: root, worktrees: try await service.worktrees(repoRoot: root)))
            } catch {
                snapshots.append(WorktreeRepoSnapshot(repoRoot: root, worktrees: [], errorMessage: error.localizedDescription))
            }
        }
        if snapshots != repos { repos = snapshots }
        hasLoaded = true
    }

    // MARK: Repositories

    /// Asks for a folder, pins its repository, and returns the repo root (nil if cancelled / not a repo).
    @discardableResult
    func addRepository() async -> String? {
        guard let url = system.chooseDirectory(prompt: "Add Repository") else { return nil }
        guard let location = RepoLocator.locate(from: Paths.canonical(url.path), excludedRoots: ["/"]) else {
            feedback.show(.error, "\(url.lastPathComponent) isn't inside a Git repository")
            return nil
        }
        pin(location.projectRoot)
        await refresh()
        return location.projectRoot
    }

    func pin(_ root: String) {
        guard !pinnedRoots.contains(root) else { return }
        pinnedRoots.append(root)
        defaults.set(pinnedRoots, forKey: Self.pinnedDefaultsKey)
    }

    func unpin(_ root: String) async {
        pinnedRoots.removeAll { $0 == root }
        discoveredRoots.remove(root)
        defaults.set(pinnedRoots, forKey: Self.pinnedDefaultsKey)
        await refresh()
    }

    // MARK: Row actions

    func openInTerminal(_ worktree: GitWorktree) {
        system.openInTerminal(URL(fileURLWithPath: worktree.path))
    }

    func revealInFinder(_ worktree: GitWorktree) {
        system.revealInFinder(URL(fileURLWithPath: worktree.path))
    }

    /// Removes a worktree. Clean trees go straight to `git worktree remove` (the row already asked
    /// for a second click). Dirty, unknown-state, or server-backed trees need an explicit alert
    /// confirmation, and only then is `--force` used. Stale (prunable) entries are pruned instead.
    func remove(_ worktree: GitWorktree, linkedPorts: [Int] = []) async {
        guard worktree.canRemove, !pendingPaths.contains(worktree.path) else { return }

        if worktree.isPrunable {
            await perform(worktree, success: "Pruned stale worktree \(worktree.name)") {
                try await self.service.prune(repoRoot: worktree.repoRoot)
            }
            return
        }

        let force = worktree.needsForceToRemove
        if force || !linkedPorts.isEmpty {
            guard system.confirm(Self.confirmation(for: worktree, linkedPorts: linkedPorts)) else { return }
        }
        await perform(worktree, success: "Removed worktree \(worktree.name) · branch \(worktree.displayBranch) kept") {
            try await self.service.remove(worktree, force: force)
        }
    }

    static func confirmation(for worktree: GitWorktree, linkedPorts: [Int]) -> ConfirmationRequest {
        var lines: [String] = []
        switch worktree.isDirty {
        case true?:
            let count = worktree.changedFileCount
            lines.append("It has \(count) uncommitted change\(count == 1 ? "" : "s"). They will be permanently deleted.")
        case nil:
            lines.append("Helmtray couldn't check it for uncommitted changes. Any it has will be permanently deleted.")
        case false?:
            break
        }
        if !linkedPorts.isEmpty {
            let ports = linkedPorts.map { ":\($0)" }.joined(separator: ", ")
            lines.append("A dev server is running from it on \(ports).")
        }
        lines.append("The branch \(worktree.displayBranch) is kept.")
        return ConfirmationRequest(
            title: "Remove worktree “\(worktree.name)”?",
            message: lines.joined(separator: "\n\n"),
            confirmTitle: worktree.needsForceToRemove ? "Delete Changes and Remove" : "Remove"
        )
    }

    private func perform(_ worktree: GitWorktree, success: String, _ action: @escaping () async throws -> Void) async {
        pendingPaths.insert(worktree.path)
        defer { pendingPaths.remove(worktree.path) }
        do {
            try await action()
            feedback.show(.success, success)
        } catch {
            feedback.show(.error, error.localizedDescription)
        }
        await refresh()
    }
}
