import SwiftUI

/// Root of the menu bar window: header, tab bar, active tab content, footer.
struct PopoverRootView: View {
    @Environment(AppState.self) private var appState

    static let width: CGFloat = 360
    static let maxHeight: CGFloat = 520

    var body: some View {
        VStack(spacing: 0) {
            HeaderBarView()
            TabBarView()
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            FooterBarView()
        }
        .frame(width: Self.width)
        .frame(minHeight: 320, idealHeight: 420, maxHeight: Self.maxHeight)
        .background(.ultraThinMaterial)
        .background(KeyboardShortcutsView())
        .background(WindowVisibilityReader { appState.setPopoverVisible($0) })
    }

    @ViewBuilder
    private var content: some View {
        switch appState.selectedTab {
        case .inbox:
            InboxTabView()
        case .servers:
            ServersTabView()
        case .mcps:
            MCPsTabView()
        case .worktrees:
            WorktreesTabView()
        }
    }
}
