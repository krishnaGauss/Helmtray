import Foundation

/// One rendered line of a unified diff.
struct DiffLine: Equatable, Sendable, Identifiable {
    enum Kind: Equatable, Sendable {
        case context
        case added
        case removed
        /// `@@ -12,3 +12,4 @@`
        case hunk
    }

    let id: Int
    let kind: Kind
    let text: String
    /// 1-based line in the old text (`nil` for added lines and hunk headers).
    let oldNumber: Int?
    /// 1-based line in the new text (`nil` for removed lines and hunk headers).
    let newNumber: Int?

    var marker: String {
        switch kind {
        case .context: " "
        case .added: "+"
        case .removed: "-"
        case .hunk: "@"
        }
    }
}

/// Lightweight line-by-line unified diff for `Edit` / `Write` tool payloads.
struct DiffPreview: Equatable, Sendable {
    var filePath: String
    var lines: [DiffLine]
    var addedCount: Int
    var removedCount: Int
    /// `Write` to a file that doesn't exist yet: every line is an addition.
    var isNewFile: Bool

    static let empty = DiffPreview(filePath: "", lines: [], addedCount: 0, removedCount: 0, isNewFile: false)

    var fileName: String { (filePath as NSString).lastPathComponent }

    /// `+12 −3`
    var statsLabel: String { "+\(addedCount) −\(removedCount)" }

    /// The unified-diff text (`+`/`-`/` ` prefixed), as `diff -u` would print the hunks.
    var unifiedText: String {
        lines.map { $0.kind == .hunk ? $0.text : $0.marker + $0.text }.joined(separator: "\n")
    }
}
