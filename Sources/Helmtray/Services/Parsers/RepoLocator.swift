import Foundation

/// Where a directory sits in Git: its working-tree root and the main repository root.
struct RepoLocation: Equatable, Hashable, Sendable {
    /// Directory containing `.git` (a folder for main checkouts, a file for linked worktrees).
    let worktreeRoot: String
    /// Main repository root. Equal to `worktreeRoot` unless this is a linked worktree.
    let projectRoot: String

    var isLinkedWorktree: Bool { worktreeRoot != projectRoot }
}

/// Walks up from a directory to find the enclosing Git checkout.
enum RepoLocator {
    /// - Parameter excludedRoots: directories never treated as a repo root (e.g. a dotfiles repo
    ///   at `~` would otherwise swallow every process under the home folder).
    static func locate(
        from path: String,
        excludedRoots: Set<String> = [NSHomeDirectory(), "/"]
    ) -> RepoLocation? {
        guard path.hasPrefix("/"), path != "/" else { return nil }
        let fileManager = FileManager.default
        // Plain string walking: URL standardization would strip a leading `/private`.
        var root = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path

        while root != "/" && !root.isEmpty {
            if excludedRoots.contains(root) { return nil }

            let gitPath = (root as NSString).appendingPathComponent(".git")
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: gitPath, isDirectory: &isDirectory) {
                if isDirectory.boolValue {
                    return RepoLocation(worktreeRoot: root, projectRoot: root)
                }
                let contents = (try? String(contentsOfFile: gitPath, encoding: .utf8)) ?? ""
                return RepoLocation(
                    worktreeRoot: root,
                    projectRoot: mainRoot(fromGitFile: contents, worktreeRoot: root)
                )
            }
            root = (root as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// Resolves the main repo from a linked worktree's `.git` file
    /// (`gitdir: /repo/.git/worktrees/<name>`). Submodules and unknown layouts
    /// are treated as their own project.
    static func mainRoot(fromGitFile contents: String, worktreeRoot: String) -> String {
        guard let line = contents.split(whereSeparator: \.isNewline).first,
              line.hasPrefix("gitdir:")
        else { return worktreeRoot }

        var gitDir = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        if !gitDir.hasPrefix("/") {
            gitDir = Paths.canonical((worktreeRoot as NSString).appendingPathComponent(gitDir))
        }
        guard let marker = gitDir.range(of: "/.git/worktrees/") else { return worktreeRoot }
        let main = String(gitDir[..<marker.lowerBound])
        return main.isEmpty ? worktreeRoot : main
    }
}
