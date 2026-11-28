import Foundation

/// The three top-level sections of the popover, in display order.
enum AppTab: Int, CaseIterable, Identifiable, Sendable {
    case servers
    case mcps
    case worktrees

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .servers: "Servers"
        case .mcps: "MCPs"
        case .worktrees: "Worktrees"
        }
    }

    var systemImage: String {
        switch self {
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
