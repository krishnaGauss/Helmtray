import Foundation
import Testing
@testable import Helmtray

@Suite("App shell")
struct AppShellTests {
    @Test("Tabs are ordered Inbox, Servers, MCPs, Worktrees (⌘1–⌘4)")
    func tabOrder() {
        #expect(AppTab.allCases == [.inbox, .servers, .mcps, .worktrees])
        #expect(AppTab.allCases.map { String($0.shortcutKey.character) } == ["1", "2", "3", "4"])
    }

    @Test("Tab label includes count")
    func tabLabel() {
        #expect(AppTab.servers.label(count: 3) == "Servers (3)")
        #expect(AppTab.mcps.label(count: 0) == "MCPs (0)")
    }

    @Test("Counts default to zero")
    @MainActor
    func defaultCounts() {
        let state = AppState(mcps: .testing(service: FakeMCPService(enabled: [:])),
                             defaults: UserDefaults(suiteName: "helmtray-shell-\(UUID().uuidString)")!)
        for tab in AppTab.allCases {
            #expect(state.count(for: tab) == 0)
        }
    }

    @Test("Closing search clears the query")
    @MainActor
    func toggleSearchClears() {
        let state = AppState(mcps: .testing(service: FakeMCPService(enabled: [:])),
                             defaults: UserDefaults(suiteName: "helmtray-shell-\(UUID().uuidString)")!)
        state.toggleSearch()
        state.searchText = "vite"
        #expect(state.isSearchActive)
        state.toggleSearch()
        #expect(!state.isSearchActive)
        #expect(state.searchText.isEmpty)
    }

    @Test("Project title falls back to All Projects")
    @MainActor
    func projectTitle() {
        let state = AppState(mcps: .testing(service: FakeMCPService(enabled: [:])),
                             defaults: UserDefaults(suiteName: "helmtray-shell-\(UUID().uuidString)")!)
        #expect(state.activeProjectTitle == "All Projects")
        state.selectProject("/Users/dev/Code/helmtray")
        #expect(state.activeProjectTitle == "helmtray")
    }
}
