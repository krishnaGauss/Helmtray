import Foundation

enum Paths {
    /// Canonical absolute path via `realpath(3)` — the same form `git` and the kernel report
    /// (`/private/var/…`). `URL.resolvingSymlinksInPath()` is *not* used because it strips a
    /// leading `/private`, which breaks comparisons with `lsof`/`git` output.
    /// Falls back to the path with `.`/`..` collapsed when it doesn't exist.
    static func canonical(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else {
            return collapsingDots(path)
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Lexically collapses `.` and `..` without touching `/private` (unlike NSString/URL standardizing).
    static func collapsingDots(_ path: String) -> String {
        var parts: [Substring] = []
        for component in path.split(separator: "/") {
            switch component {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(component)
            }
        }
        return "/" + parts.joined(separator: "/")
    }
}
