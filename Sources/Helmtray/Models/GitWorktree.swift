import Foundation

/// One checkout listed by `git worktree list --porcelain`.
struct GitWorktree: Identifiable, Hashable, Sendable {
    /// Symlink-resolved path, so it compares equal to `lsof` working directories.
    let path: String
    /// Main repository root this worktree belongs to.
    let repoRoot: String
    let head: String?
    /// Short branch name (`feature/login`), `nil` when detached or bare.
    let branch: String?
    let isMain: Bool
    let isBare: Bool
    let isDetached: Bool
    let isLocked: Bool
    let lockReason: String?
    let isPrunable: Bool
    /// `nil` when unknown (status timed out / failed / path missing).
    var isDirty: Bool?
    var changedFileCount: Int = 0

    var id: String { path }

    var name: String { URL(fileURLWithPath: path).lastPathComponent }

    var shortHead: String? { head.map { String($0.prefix(7)) } }

    var displayBranch: String {
        if let branch { return branch }
        if isBare { return "(bare)" }
        return "detached @ \(shortHead ?? "?")"
    }

    /// Removing without `--force` is only attempted when the tree is known to be clean.
    var needsForceToRemove: Bool { isDirty != false }

    var canRemove: Bool { !isMain && !isBare && !isLocked }

    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return true }
        return [displayBranch, name, path].contains { $0.lowercased().contains(needle) }
    }
}

/// Worktrees for one repository, or the error that prevented listing them.
struct WorktreeRepoSnapshot: Identifiable, Hashable, Sendable {
    let repoRoot: String
    var worktrees: [GitWorktree]
    var errorMessage: String?

    var id: String { repoRoot }
    var name: String { URL(fileURLWithPath: repoRoot).lastPathComponent }
}
