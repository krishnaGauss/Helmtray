import SwiftUI

/// Invisible buttons that carry the popover's global shortcuts:
/// `⌘1` `⌘2` `⌘3` switch tabs, `⌘K` toggles search.
struct KeyboardShortcutsView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        ZStack {
            ForEach(AppTab.allCases) { tab in
                Button(tab.title) { appState.selectedTab = tab }
                    .keyboardShortcut(tab.shortcutKey, modifiers: .command)
            }
            Button("Search") { appState.toggleSearch() }
                .keyboardShortcut("k", modifiers: .command)
        }
        .buttonStyle(.plain)
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension AppTab {
    /// `1`, `2`, `3` — paired with ⌘.
    var shortcutKey: KeyEquivalent {
        KeyEquivalent(Character(String(rawValue + 1)))
    }
}
