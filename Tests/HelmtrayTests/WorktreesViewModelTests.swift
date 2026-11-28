import Foundation
import os
import Testing
@testable import Helmtray

final class FakeGitService: GitWorktreeServicing {
    private struct State {
        var byRepo: [String: [GitWorktree]] = [:]
        var removed: [(path: String, force: Bool)] = []
        var pruned: [String] = []
    }

    private let state: OSAllocatedUnfairLock<State>

    init(_ byRepo: [String: [GitWorktree]]) {
        state = OSAllocatedUnfairLock(initialState: State(byRepo: byRepo))
    }

    var removed: [String] { state.withLock { $0.removed.map { "\($0.force ? "force" : "plain"):\($0.path)" } } }
    var pruned: [String] { state.withLock { $0.pruned } }

    func worktrees(repoRoot: String) async throws -> [GitWorktree] {
        guard let list = state.withLock({ $0.byRepo[repoRoot] }) else {
            throw GitWorktreeError.commandFailed("not a git repository")
        }
        return list
    }

    func remove(_ worktree: GitWorktree, force: Bool) async throws {
        state.withLock { $0.removed.append((worktree.path, force)) }
    }

    func prune(repoRoot: String) async throws {
        state.withLock { $0.pruned.append(repoRoot) }
    }
}

func worktree(_ path: String, repo: String = "/code/shop", dirty: Bool? = false, main: Bool = false,
              prunable: Bool = false, changes: Int = 0) -> GitWorktree {
    GitWorktree(path: path, repoRoot: repo, head: "abcdef1234", branch: URL(fileURLWithPath: path).lastPathComponent,
                isMain: main, isBare: false, isDetached: false, isLocked: false, lockReason: nil,
                isPrunable: prunable, isDirty: dirty, changedFileCount: changes)
}

@MainActor
@Suite("Worktrees view model")
struct WorktreesViewModelTests {
    let main = worktree("/code/shop", main: true)
    let clean = worktree("/code/shop-clean")
    let dirty = worktree("/code/shop-dirty", dirty: true, changes: 3)
    let unknown = worktree("/code/shop-unknown", dirty: nil)
    let stale = worktree("/code/shop-gone", dirty: nil, prunable: true)

    private func makeViewModel(pinned: [String] = []) -> (WorktreesViewModel, FakeGitService, FakeSystemActions, UserDefaults) {
        let defaults = UserDefaults(suiteName: "helmtray-tests-\(UUID().uuidString)")!
        defaults.set(pinned, forKey: WorktreesViewModel.pinnedDefaultsKey)
        let service = FakeGitService(["/code/shop": [main, clean, dirty, unknown, stale], "/code/blog": [worktree("/code/blog", repo: "/code/blog", main: true)]])
        let system = FakeSystemActions()
        return (WorktreesViewModel(service: service, system: system, defaults: defaults), service, system, defaults)
    }

    @Test("Clean worktree: no alert, no --force")
    func removeClean() async {
        let (viewModel, service, system, _) = makeViewModel()
        await viewModel.remove(clean)
        #expect(system.confirmations.isEmpty)
        #expect(service.removed == ["plain:/code/shop-clean"])
        #expect(viewModel.feedback.current?.kind == .success)
    }

    @Test("Dirty worktree: declining the alert removes nothing")
    func removeDirtyDeclined() async {
        let (viewModel, service, system, _) = makeViewModel()
        system.confirmAnswer = false
        await viewModel.remove(dirty)
        #expect(system.confirmations.count == 1)
        #expect(system.confirmations[0].message.contains("3 uncommitted changes"))
        #expect(service.removed.isEmpty)
    }

    @Test("Dirty or unknown worktree: --force only after explicit confirmation", arguments: [true, false])
    func removeDirtyConfirmed(useUnknown: Bool) async {
        let (viewModel, service, system, _) = makeViewModel()
        system.confirmAnswer = true
        let target = useUnknown ? unknown : dirty
        await viewModel.remove(target)
        #expect(system.confirmations.first?.confirmTitle == "Delete Changes and Remove")
        #expect(service.removed == ["force:\(target.path)"])
    }

    @Test("Clean worktree with a running server still asks, but doesn't force")
    func removeWithServer() async {
        let (viewModel, service, system, _) = makeViewModel()
        system.confirmAnswer = true
        await viewModel.remove(clean, linkedPorts: [3000])
        #expect(system.confirmations.first?.message.contains(":3000") == true)
        #expect(system.confirmations.first?.confirmTitle == "Remove")
        #expect(service.removed == ["plain:/code/shop-clean"])
    }

    @Test("Main worktree is never removed; stale entries are pruned")
    func mainAndStale() async {
        let (viewModel, service, system, _) = makeViewModel()
        await viewModel.remove(main)
        await viewModel.remove(stale)
        #expect(service.removed.isEmpty)
        #expect(service.pruned == ["/code/shop"])
        #expect(system.confirmations.isEmpty)
    }

    @Test("Linked ports match the server's worktree root exactly")
    func linkedPorts() {
        let servers = [
            DevServer.fixture(pid: 1, ports: [5173, 24678], projectRoot: "/code/shop", worktreeRoot: "/code/shop-clean"),
            DevServer.fixture(pid: 2, ports: [3000], projectRoot: "/code/shop"),
        ]
        #expect(WorktreesViewModel.linkedPorts(for: clean, servers: servers) == [5173, 24678])
        #expect(WorktreesViewModel.linkedPorts(for: main, servers: servers) == [3000])
        #expect(WorktreesViewModel.linkedPorts(for: dirty, servers: servers).isEmpty)
    }

    @Test("Repos = pinned ∪ discovered (sticky for the session); failures listed with an error")
    func repoSources() async {
        let (viewModel, _, _, defaults) = makeViewModel(pinned: ["/code/blog"])
        await viewModel.refresh(discovered: ["/code/shop", "/code/missing"])
        #expect(viewModel.repos.map(\.name) == ["blog", "missing", "shop"])
        #expect(viewModel.repos[1].errorMessage == "not a git repository")
        #expect(viewModel.totalCount == 6)

        await viewModel.refresh(discovered: [])
        #expect(viewModel.repos.count == 3, "discovered repos stay after their server stops")

        await viewModel.unpin("/code/blog")
        #expect(defaults.stringArray(forKey: WorktreesViewModel.pinnedDefaultsKey) == [])
        #expect(!viewModel.repos.contains { $0.name == "blog" })
    }

    @Test("Search filters by branch or folder")
    func search() async {
        let (viewModel, _, _, _) = makeViewModel()
        await viewModel.refresh(discovered: ["/code/shop", "/code/blog"])
        #expect(viewModel.visibleRepos(query: "dirty").flatMap(\.worktrees).map(\.name) == ["shop-dirty"])
        #expect(viewModel.visibleRepos(query: "zzz").isEmpty)
    }

    @Test("Terminal and Finder open the worktree folder")
    func openActions() {
        let (viewModel, _, system, _) = makeViewModel()
        viewModel.openInTerminal(clean)
        viewModel.revealInFinder(dirty)
        #expect(system.terminals == [URL(fileURLWithPath: "/code/shop-clean")])
        #expect(system.revealed == [URL(fileURLWithPath: "/code/shop-dirty")])
    }
}
