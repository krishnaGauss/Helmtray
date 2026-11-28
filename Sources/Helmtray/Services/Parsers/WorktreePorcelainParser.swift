import Foundation

/// Pure parser for `git worktree list --porcelain`: blank-line separated records of
/// `worktree <path>`, `HEAD <sha>`, `branch refs/heads/<name>`, and flag lines
/// (`bare`, `detached`, `locked [reason]`, `prunable [reason]`). The first record is the main worktree.
enum WorktreePorcelainParser {
    static func parse(
        _ output: String,
        repoRoot: String,
        resolvePath: (String) -> String = { $0 }
    ) -> [GitWorktree] {
        var results: [GitWorktree] = []
        var record: [Substring] = []

        func flush() {
            if let worktree = makeWorktree(record, repoRoot: repoRoot, isMain: results.isEmpty, resolvePath: resolvePath) {
                results.append(worktree)
            }
            record.removeAll()
        }

        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.isEmpty { flush() } else { record.append(line) }
        }
        flush()
        return results
    }

    private static func makeWorktree(
        _ lines: [Substring],
        repoRoot: String,
        isMain: Bool,
        resolvePath: (String) -> String
    ) -> GitWorktree? {
        guard let first = lines.first, first.hasPrefix("worktree ") else { return nil }
        let path = resolvePath(String(first.dropFirst("worktree ".count)))

        var head: String?
        var branch: String?
        var isBare = false, isDetached = false, isLocked = false, isPrunable = false
        var lockReason: String?

        for line in lines.dropFirst() {
            let (key, value) = split(line)
            switch key {
            case "HEAD": head = value
            case "branch": branch = value.map(shortBranch)
            case "bare": isBare = true
            case "detached": isDetached = true
            case "locked": isLocked = true; lockReason = value
            case "prunable": isPrunable = true
            default: continue
            }
        }

        return GitWorktree(
            path: path,
            repoRoot: repoRoot,
            head: head,
            branch: branch,
            isMain: isMain,
            isBare: isBare,
            isDetached: isDetached,
            isLocked: isLocked,
            lockReason: lockReason,
            isPrunable: isPrunable,
            isDirty: nil
        )
    }

    private static func split(_ line: Substring) -> (String, String?) {
        guard let space = line.firstIndex(of: " ") else { return (String(line), nil) }
        let value = line[line.index(after: space)...]
        return (String(line[..<space]), value.isEmpty ? nil : String(value))
    }

    static func shortBranch(_ ref: String) -> String {
        ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : ref
    }

    /// Counts entries in `git status --porcelain` output.
    static func changedFileCount(statusOutput: String) -> Int {
        statusOutput.split(whereSeparator: \.isNewline).filter { !$0.isEmpty }.count
    }
}
