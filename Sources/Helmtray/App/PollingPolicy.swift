import Foundation

/// How often Helmtray re-scans. Fast while the popover is on screen, slow in the
/// background so CPU stays near zero; configs and worktrees refresh every Nth scan.
struct PollingPolicy: Equatable, Sendable {
    var visibleInterval: Duration = .seconds(3)
    var hiddenInterval: Duration = .seconds(15)
    /// MCP configs and worktrees change rarely; re-read them every N port scans.
    var slowRefreshEvery = 5

    func interval(isVisible: Bool) -> Duration {
        isVisible ? visibleInterval : hiddenInterval
    }

    /// Tick 0 (first launch / popover just opened) always does the full refresh.
    func isSlowTick(_ tick: Int) -> Bool {
        tick % max(slowRefreshEvery, 1) == 0
    }
}
