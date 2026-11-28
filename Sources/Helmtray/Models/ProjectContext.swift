import Foundation

/// A Git project (main repository root) with its running dev servers and worktrees.
struct ProjectContext: Identifiable, Hashable, Sendable {
    let rootPath: String
    var servers: [DevServer]
    var worktrees: [GitWorktree] = []

    var id: String { rootPath }

    var name: String { URL(fileURLWithPath: rootPath).lastPathComponent }

    var totalRSSKilobytes: Int { servers.reduce(0) { $0 + $1.rssKilobytes } }

    /// Groups servers by `projectRoot`. Servers outside any repo are returned separately.
    static func group(_ servers: [DevServer]) -> (projects: [ProjectContext], other: [DevServer]) {
        var byRoot: [String: [DevServer]] = [:]
        var other: [DevServer] = []
        for server in servers {
            if let root = server.projectRoot {
                byRoot[root, default: []].append(server)
            } else {
                other.append(server)
            }
        }
        let projects = byRoot
            .map { ProjectContext(rootPath: $0.key, servers: $0.value.sortedByPort()) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return (projects, other.sortedByPort())
    }
}

extension ProjectContext {
    /// Every project Helmtray knows about: repos with running servers, listed worktree repos,
    /// and any extra roots (pinned / currently selected). Sorted by name.
    static func catalog(
        servers: [DevServer],
        repos: [WorktreeRepoSnapshot],
        extraRoots: [String] = []
    ) -> [ProjectContext] {
        let roots = Set(servers.compactMap(\.projectRoot))
            .union(repos.map(\.repoRoot))
            .union(extraRoots)
        return roots
            .map { root in
                ProjectContext(
                    rootPath: root,
                    servers: servers.filter { $0.projectRoot == root }.sortedByPort(),
                    worktrees: repos.first { $0.repoRoot == root }?.worktrees ?? []
                )
            }
            .sorted { ($0.name.lowercased(), $0.rootPath) < ($1.name.lowercased(), $1.rootPath) }
    }
}

extension Array where Element == DevServer {
    func sortedByPort() -> [DevServer] {
        sorted { ($0.primaryPort, $0.pid) < ($1.primaryPort, $1.pid) }
    }
}
