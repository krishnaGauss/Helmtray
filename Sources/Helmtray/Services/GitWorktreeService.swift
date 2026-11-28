import Foundation

enum GitWorktreeError: Error, LocalizedError, Equatable {
    case commandFailed(String)
    case notRemovable(String)

    var errorDescription: String? {
        switch self {
        case let .commandFailed(message): message
        case let .notRemovable(reason): reason
        }
    }
}

protocol GitWorktreeServicing: Sendable {
    /// Lists worktrees with dirty state filled in.
    func worktrees(repoRoot: String) async throws -> [GitWorktree]
    /// `git worktree remove`; `force` is passed only after the user explicitly confirmed.
    func remove(_ worktree: GitWorktree, force: Bool) async throws
    /// `git worktree prune`: drops metadata for worktrees whose folder no longer exists.
    func prune(repoRoot: String) async throws
}

/// `git` CLI based worktree inspector. Background reads use `--no-optional-locks`
/// so polling never takes `index.lock` out from under the user's own git commands.
struct GitWorktreeService: GitWorktreeServicing {
    static let gitPath = "/usr/bin/git"

    private let shell: any ShellRunning
    private let statusTimeout: Duration

    init(shell: any ShellRunning = ShellRunner(), statusTimeout: Duration = .seconds(5)) {
        self.shell = shell
        self.statusTimeout = statusTimeout
    }

    func worktrees(repoRoot: String) async throws -> [GitWorktree] {
        let result = try await shell.run(
            Self.gitPath, ["--no-optional-locks", "-C", repoRoot, "worktree", "list", "--porcelain"]
        )
        guard result.succeeded else {
            throw GitWorktreeError.commandFailed(Self.message(from: result, fallback: "git worktree list failed"))
        }
        let listed = WorktreePorcelainParser.parse(result.stdout, repoRoot: repoRoot, resolvePath: Paths.canonical)

        return await withTaskGroup(of: (Int, GitWorktree).self) { group in
            for (index, worktree) in listed.enumerated() {
                group.addTask { (index, await withStatus(worktree)) }
            }
            var filled = listed
            for await (index, worktree) in group { filled[index] = worktree }
            return filled
        }
    }

    private func withStatus(_ worktree: GitWorktree) async -> GitWorktree {
        guard !worktree.isBare, !worktree.isPrunable else { return worktree }
        var copy = worktree
        let result = try? await shell.run(
            Self.gitPath, ["--no-optional-locks", "-C", worktree.path, "status", "--porcelain"],
            timeout: statusTimeout
        )
        if let result, result.succeeded {
            copy.changedFileCount = WorktreePorcelainParser.changedFileCount(statusOutput: result.stdout)
            copy.isDirty = copy.changedFileCount > 0
        }
        return copy
    }

    func remove(_ worktree: GitWorktree, force: Bool) async throws {
        guard worktree.canRemove else {
            throw GitWorktreeError.notRemovable(
                worktree.isMain ? "The main worktree can't be removed"
                    : worktree.isLocked ? "Worktree is locked\(worktree.lockReason.map { " (\($0))" } ?? "")"
                    : "Bare repositories can't be removed"
            )
        }
        var arguments = ["-C", worktree.repoRoot, "worktree", "remove"]
        if force { arguments.append("--force") }
        arguments.append(worktree.path)

        let result = try await shell.run(Self.gitPath, arguments, timeout: .seconds(30))
        guard result.succeeded else {
            throw GitWorktreeError.commandFailed(Self.message(from: result, fallback: "git worktree remove failed"))
        }
    }

    func prune(repoRoot: String) async throws {
        let result = try await shell.run(Self.gitPath, ["-C", repoRoot, "worktree", "prune"])
        guard result.succeeded else {
            throw GitWorktreeError.commandFailed(Self.message(from: result, fallback: "git worktree prune failed"))
        }
    }

    private static func message(from result: ShellResult, fallback: String) -> String {
        if result.timedOut { return "\(fallback) (timed out)" }
        let text = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? fallback : text.replacingOccurrences(of: "fatal: ", with: "")
    }
}
