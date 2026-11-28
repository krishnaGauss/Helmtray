import Foundation

/// A process listening on one or more local TCP ports.
struct DevServer: Identifiable, Hashable, Sendable {
    let pid: Int32
    /// All listening ports for this process, sorted ascending and de-duplicated.
    let ports: [Int]
    /// Short process name as reported by `lsof` (may be truncated).
    let processName: String
    /// Full command line from `ps`, clipped for display.
    let command: String
    /// Human label such as `Next.js`, `Postgres`, `Node.js`.
    let framework: String
    /// Resident memory in kilobytes.
    let rssKilobytes: Int
    let workingDirectory: String?
    /// Root of the Git working tree containing `workingDirectory` (may be a linked worktree).
    let worktreeRoot: String?
    /// Root of the main repository; equals `worktreeRoot` unless it is a linked worktree.
    let projectRoot: String?

    var id: Int32 { pid }

    /// Lowest listening port; what the row's primary pill shows.
    var primaryPort: Int { ports.first ?? 0 }

    var isInProject: Bool { projectRoot != nil }

    var localURL: URL? { URL(string: "http://localhost:\(primaryPort)") }

    var memoryDescription: String {
        Self.formatMemory(kilobytes: rssKilobytes)
    }

    /// Name of the folder the server runs from (worktree root when inside a repo).
    var locationName: String? {
        guard let path = worktreeRoot ?? workingDirectory, path != "/" else { return nil }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    static func formatMemory(kilobytes: Int) -> String {
        let mb = Double(kilobytes) / 1024
        if mb >= 1024 {
            return String(format: "%.1f GB", mb / 1024)
        }
        return mb >= 10 ? String(format: "%.0f MB", mb) : String(format: "%.1f MB", mb)
    }

    /// True when any searchable field contains `query` (case-insensitive).
    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return true }
        let haystack = [framework, processName, command, locationName ?? "", "\(pid)"]
            + ports.map { ":\($0)" }
        return haystack.contains { $0.lowercased().contains(needle) }
    }
}
