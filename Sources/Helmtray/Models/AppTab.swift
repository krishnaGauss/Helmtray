import Foundation

/// The top-level sections of the popover, in display order (`⌘1`–`⌘4`).
enum AppTab: Int, CaseIterable, Identifiable, Sendable {
    case inbox
    case servers
    case mcps
    case worktrees

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .inbox: "Inbox"
        case .servers: "Servers"
        case .mcps: "MCPs"
        case .worktrees: "Worktrees"
        }
    }

    var systemImage: String {
        switch self {
        case .inbox: "tray.full"
        case .servers: "server.rack"
        case .mcps: "cpu"
        case .worktrees: "arrow.triangle.branch"
        }
    }

    /// Tab title with its item count, e.g. `Servers (3)`.
    func label(count: Int) -> String {
        "\(title) (\(count))"
    }
}
