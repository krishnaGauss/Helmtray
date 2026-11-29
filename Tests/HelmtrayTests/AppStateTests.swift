import Foundation
import Testing
@testable import Helmtray

@MainActor
@Suite("App state integration")
struct AppStateTests {
    let shopWeb = DevServer.fixture(pid: 10, ports: [3000], framework: "Next.js", projectRoot: "/code/shop")
    let shopAPI = DevServer.fixture(pid: 11, ports: [8000], framework: "FastAPI", projectRoot: "/code/shop",
                                    worktreeRoot: "/code/shop-api")
    let blog = DevServer.fixture(pid: 12, ports: [4321], framework: "Astro", projectRoot: "/code/blog")
    let postgres = DevServer.fixture(pid: 13, ports: [5432], framework: "Postgres")

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "helmtray-appstate-\(UUID().uuidString)")!
    }

    private func makeState(defaults: UserDefaults? = nil, pinned: [String] = []) async -> (AppState, FakeProcessControl) {
        let defaults = defaults ?? makeDefaults()
        defaults.set(pinned, forKey: WorktreesViewModel.pinnedDefaultsKey)
        let control = FakeProcessControl()
        let servers = ServersViewModel(scanner: FakeScanner([shopWeb, shopAPI, blog, postgres]),
                                       control: control, system: FakeSystemActions())
        let mcps = MCPViewModel.testing(service: FakeMCPService(enabled: ["cursor/a": true, "cursor/b": false]))
        let git = FakeGitService([
            "/code/shop": [worktree("/code/shop", main: true), worktree("/code/shop-api")],
            "/code/blog": [worktree("/code/blog", repo: "/code/blog", main: true)],
            "/code/notes": [worktree("/code/notes", repo: "/code/notes", main: true)],
        ])
        let worktrees = WorktreesViewModel(service: git, system: FakeSystemActions(), defaults: defaults)
        let state = AppState(servers: servers, mcps: mcps, worktrees: worktrees, defaults: defaults)
        await state.refresh(full: true)
        return (state, control)
    }

    @Test("A full refresh loads ports, MCPs and worktrees for discovered repos")
    func fullRefresh() async {
        let (state, _) = await makeState()
        #expect(state.count(for: .servers) == 4)
        #expect(state.count(for: .mcps) == 2)
        #expect(state.count(for: .worktrees) == 3)
    }

    @Test("Project catalog = server repos ∪ worktree repos ∪ pinned")
    func catalog() async {
        let (state, _) = await makeState(pinned: ["/code/notes"])
        await state.refreshWorktrees()
        #expect(state.projects.map(\.name) == ["blog", "notes", "shop"])
        let shop = state.projects.first { $0.name == "shop" }
        #expect(shop?.servers.map(\.pid) == [10, 11])
        #expect(shop?.worktrees.count == 2)
    }

    @Test("Selecting a project scopes every tab's count and the footer's Stop All")
    func scoping() async {
        let (state, control) = await makeState()
        state.selectProject("/code/shop")
        #expect(state.activeProjectTitle == "shop")
        #expect(state.activeProject?.servers.count == 2)
        #expect(state.count(for: .servers) == 2, "Other Ports and other projects hidden")
        #expect(state.count(for: .worktrees) == 2)
        #expect(state.mcps.projectRoot == "/code/shop", "project .mcp.json is included")

        let sections = state.servers.sections(query: "", projectRoot: state.activeProjectRoot)
        #expect(sections.projects.map(\.name) == ["shop"])
        #expect(sections.other.isEmpty)

        await state.servers.stopAllProjectServers(in: state.activeProjectRoot)
        #expect(control.terminatedPIDs == [10, 11], "blog and postgres untouched")
    }

    @Test("Search combines with project scope")
    func searchWithinProject() async {
        let (state, _) = await makeState()
        state.selectProject("/code/shop")
        #expect(state.servers.filtered(query: "astro", projectRoot: state.activeProjectRoot).isEmpty)
        #expect(state.servers.filtered(query: "fastapi", projectRoot: state.activeProjectRoot).map(\.pid) == [11])
        #expect(state.worktrees.visibleRepos(query: "api", projectRoot: "/code/shop").flatMap(\.worktrees).map(\.name) == ["shop-api"])
        #expect(state.worktrees.visibleRepos(query: "", projectRoot: "/code/blog").map(\.name) == ["blog"])
    }

    @Test("Active project persists and is restored only if the folder still exists")
    func persistence() async throws {
        let defaults = makeDefaults()
        let existing = FileManager.default.temporaryDirectory.path
        let (state, _) = await makeState(defaults: defaults)
        state.selectProject(existing)
        #expect(defaults.string(forKey: AppState.activeProjectKey) == existing)

        let (restored, _) = await makeState(defaults: defaults)
        #expect(restored.activeProjectRoot == existing)
        #expect(restored.mcps.projectRoot == existing)

        defaults.set("/definitely/not/here", forKey: AppState.activeProjectKey)
        let (missing, _) = await makeState(defaults: defaults)
        #expect(missing.activeProjectRoot == nil)

        restored.selectProject(nil)
        #expect(defaults.string(forKey: AppState.activeProjectKey) == nil)
        #expect(restored.activeProjectTitle == "All Projects")
    }

    @Test("Polling is fast only while the popover is visible")
    func visibilityPolling() async {
        let (state, _) = await makeState()
        #expect(state.pollInterval == .seconds(15))
        state.start()
        state.setPopoverVisible(true)
        #expect(state.pollInterval == .seconds(3))
        #expect(state.isPolling, "opening restarts the loop for an immediate refresh")
        state.setPopoverVisible(false)
        #expect(state.pollInterval == .seconds(15))
        state.stop()
        #expect(!state.isPolling)
        state.setPopoverVisible(true)
        #expect(!state.isPolling, "visibility never starts polling on its own")
    }

    @Test("Polling policy cadence")
    func policy() {
        let policy = PollingPolicy()
        #expect(policy.interval(isVisible: true) == .seconds(3))
        #expect(policy.interval(isVisible: false) == .seconds(15))
        #expect((0..<11).filter(policy.isSlowTick) == [0, 5, 10])
        #expect(PollingPolicy(slowRefreshEvery: 0).isSlowTick(3), "guards against zero")
    }

    @Test("Tab shortcuts map to ⌘1–⌘4")
    func shortcuts() {
        #expect(AppTab.allCases.map { String($0.shortcutKey.character) } == ["1", "2", "3", "4"])
    }
}
