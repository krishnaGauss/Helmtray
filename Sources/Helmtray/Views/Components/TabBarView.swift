import SwiftUI

/// Native segmented control: `Servers (N) | MCPs (N) | Worktrees (N)`.
struct TabBarView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var state = appState
        Picker("Section", selection: $state.selectedTab) {
            ForEach(AppTab.allCases) { tab in
                Text(tab.label(count: appState.count(for: tab)))
                    .tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .help("⌘1 Servers · ⌘2 MCPs · ⌘3 Worktrees")
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }
}
