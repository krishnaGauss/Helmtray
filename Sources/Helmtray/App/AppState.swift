import Foundation
import Observation

/// Shared coordinator for the popover: owns feature view models, UI shell state,
/// the active project, and the background polling loop.
@MainActor
@Observable
final class AppState {
    static let activeProjectKey = "activeProjectRoot"

    var selectedTab: AppTab = .servers

    var isSearchActive = false
    var searchText = ""

    /// Root of the project every tab is scoped to; `nil` means "All Projects".
    private(set) var activeProjectRoot: String?
    private(set) var isPopoverVisible = false

    let inbox: InboxViewModel
    let servers: ServersViewModel
    let mcps: MCPViewModel
    let worktrees: WorktreesViewModel

    @ObservationIgnored var policy = PollingPolicy()
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults

    /// - Parameter inbox: defaults to an offline Inbox (no bridge, no files touched); the app passes `.live()`.
    init(
        inbox: InboxViewModel = InboxViewModel(bridge: nil, token: nil),
        servers: ServersViewModel = ServersViewModel(),
        mcps: MCPViewModel = MCPViewModel(),
        worktrees: WorktreesViewModel = WorktreesViewModel(),
        defaults: UserDefaults = .standard
    ) {
        self.inbox = inbox
        self.servers = servers
        self.mcps = mcps
        self.worktrees = worktrees
        self.defaults = defaults

        if let saved = defaults.string(forKey: Self.activeProjectKey),
           FileManager.default.fileExists(atPath: saved) {
            activeProjectRoot = saved
            mcps.projectRoot = saved
        }

        inbox.onReceive = { [weak self] in
            // Next time the popover opens, it opens on the Inbox (never yank a visible tab away).
            guard let self, !self.isPopoverVisible else { return }
            self.selectedTab = .inbox
        }
        inbox.onInspect = { [weak self] in
            guard let self else { return }
            self.selectedTab = .inbox
            if !self.isPopoverVisible { MenuBarOpener.openPopover() }
        }
    }

    // MARK: Polling

    var pollInterval: Duration { policy.interval(isVisible: isPopoverVisible) }

    var isPolling: Bool { pollTask != nil }

    /// Starts polling immediately, so data is ready before the popover is first opened.
    func start() {
        guard pollTask == nil else { return }
        Task { await inbox.start() }
        pollTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh(full: self.policy.isSlowTick(tick))
                tick += 1
                try? await Task.sleep(for: self.pollInterval)
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Ports every tick; MCP configs and worktrees on full refreshes.
    func refresh(full: Bool) async {
        async let ports: Void = servers.refresh()
        if full { await mcps.refresh() }
        await ports
        if full { await refreshWorktrees() }
    }

    /// Called by the popover's window observer. Opening restarts the loop, which
    /// triggers an immediate full refresh; closing drops to the slow interval.
    func setPopoverVisible(_ visible: Bool) {
        guard visible != isPopoverVisible else { return }
        isPopoverVisible = visible
        if visible, isPolling {
            stop()
            start()
        }
    }

    /// Re-lists worktrees for pinned repos, the active project, and every repo a server runs in.
    func refreshWorktrees() async {
        var discovered = servers.servers.compactMap(\.projectRoot)
        if let activeProjectRoot { discovered.append(activeProjectRoot) }
        await worktrees.refresh(discovered: discovered)
    }

    // MARK: Projects

    var projects: [ProjectContext] {
        ProjectContext.catalog(
            servers: servers.servers,
            repos: worktrees.repos,
            extraRoots: worktrees.pinnedRoots + [activeProjectRoot].compactMap { $0 }
        )
    }

    var activeProject: ProjectContext? {
        guard let activeProjectRoot else { return nil }
        return projects.first { $0.rootPath == activeProjectRoot }
    }

    var activeProjectTitle: String {
        activeProjectRoot.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "All Projects"
    }

    /// Scopes all three tabs (and the project's `.mcp.json`) to `root`, or clears the scope.
    func selectProject(_ root: String?) {
        guard root != activeProjectRoot else { return }
        activeProjectRoot = root
        if let root {
            defaults.set(root, forKey: Self.activeProjectKey)
        } else {
            defaults.removeObject(forKey: Self.activeProjectKey)
        }
        mcps.projectRoot = root
        Task {
            await mcps.refresh()
            await refreshWorktrees()
        }
    }

    func addRepositoryAndSelect() async {
        if let root = await worktrees.addRepository() {
            selectProject(root)
        }
    }

    // MARK: Tabs & search

    /// Tab badge counts, scoped to the active project (search doesn't change them).
    func count(for tab: AppTab) -> Int {
        switch tab {
        case .inbox: inbox.pendingCount
        case .servers: servers.filtered(query: "", projectRoot: activeProjectRoot).count
        case .mcps: mcps.totalCount
        case .worktrees: worktrees.count(in: activeProjectRoot)
        }
    }

    func toggleSearch() {
        isSearchActive.toggle()
        if !isSearchActive {
            searchText = ""
        }
    }
}
