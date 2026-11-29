import SwiftUI

/// Segmented-style tab bar: `Inbox ② | Servers 3 | MCPs 5 | Worktrees 2`.
/// The Inbox count is an amber badge while approvals are waiting.
struct TabBarView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppTab.allCases) { tab in
                TabButton(
                    tab: tab,
                    count: appState.count(for: tab),
                    isSelected: appState.selectedTab == tab
                ) {
                    appState.selectedTab = tab
                }
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
        .help("⌘1 Inbox · ⌘2 Servers · ⌘3 MCPs · ⌘4 Worktrees")
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }
}

private struct TabButton: View {
    let tab: AppTab
    let count: Int
    let isSelected: Bool
    let action: () -> Void

    private var showsBadge: Bool { tab == .inbox && count > 0 }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(tab.title)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                if showsBadge {
                    Text("\(count)")
                        .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(.black)
                        .padding(.horizontal, 5)
                        .frame(minWidth: 15, minHeight: 15)
                        .background(Color.orange, in: Capsule())
                } else if tab != .inbox {
                    Text("\(count)")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(isSelected ? Color(nsColor: .controlBackgroundColor) : .clear)
                    .shadow(color: .black.opacity(isSelected ? 0.12 : 0), radius: 1, y: 0.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.label(count: count))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
