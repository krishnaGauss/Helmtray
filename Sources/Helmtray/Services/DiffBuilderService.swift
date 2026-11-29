import Foundation

/// Pure line diff (LCS) producing unified-diff hunks for `Edit` / `Write` payloads.
enum DiffBuilderService {
    static let contextLines = 3
    /// Above this many cells the middle block is shown as a plain replace instead of an exact LCS.
    static let maxLCSCells = 2_000_000
    /// Existing files larger than this aren't read to diff a `Write`.
    static let maxFileBytes = 512 * 1024

    private enum Op: Equatable {
        case equal(old: Int, new: Int)
        case delete(old: Int)
        case insert(new: Int)
    }

    /// Diff of `old` → `new`. `startLine` offsets line numbers (an `Edit` snippet's position in its file).
    static func diff(old: String, new: String, filePath: String, startLine: Int = 1, isNewFile: Bool = false) -> DiffPreview {
        let oldLines = splitLines(old)
        let newLines = splitLines(new)
        let ops = operations(oldLines, newLines)
        let added = ops.filter { if case .insert = $0 { true } else { false } }.count
        let removed = ops.filter { if case .delete = $0 { true } else { false } }.count
        let lines = hunks(ops, oldLines: oldLines, newLines: newLines, offset: startLine - 1)
        return DiffPreview(filePath: filePath, lines: lines, addedCount: added, removedCount: removed, isNewFile: isNewFile)
    }

    /// `Edit`: diff `old_string` → `new_string`, numbered from where `old_string` sits in the file when readable.
    static func editDiff(filePath: String, oldString: String, newString: String, fileContents: String?) -> DiffPreview {
        var startLine = 1
        if let fileContents, let range = fileContents.range(of: oldString) {
            startLine = fileContents[..<range.lowerBound].reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
        }
        return diff(old: oldString, new: newString, filePath: filePath, startLine: startLine)
    }

    /// `Write`: diff the current file (if any) → `content`; a missing file is all additions.
    static func writeDiff(filePath: String, content: String, existingContents: String?) -> DiffPreview {
        diff(old: existingContents ?? "", new: content, filePath: filePath, isNewFile: existingContents == nil)
    }

    /// Reads a small UTF-8 file for diffing; `nil` if missing, too big or binary.
    static func readSmallFile(_ path: String) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              (attributes[.type] as? FileAttributeType) == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.intValue, size <= maxFileBytes,
              let data = FileManager.default.contents(atPath: path)
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func splitLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() } // trailing newline isn't an extra empty line
        return lines
    }

    // MARK: LCS

    private static func operations(_ old: [String], _ new: [String]) -> [Op] {
        // Common prefix / suffix first: Edit snippets usually differ in a few lines.
        var prefix = 0
        while prefix < old.count, prefix < new.count, old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < old.count - prefix, suffix < new.count - prefix,
              old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }

        var ops = (0..<prefix).map { Op.equal(old: $0, new: $0) }
        let oldMiddle = prefix..<(old.count - suffix)
        let newMiddle = prefix..<(new.count - suffix)

        if oldMiddle.count * newMiddle.count > maxLCSCells {
            ops += oldMiddle.map { Op.delete(old: $0) }
            ops += newMiddle.map { Op.insert(new: $0) }
        } else {
            ops += lcs(old, oldMiddle, new, newMiddle)
        }
        ops += (0..<suffix).map { Op.equal(old: old.count - suffix + $0, new: new.count - suffix + $0) }
        return ops
    }

    private static func lcs(_ old: [String], _ oldRange: Range<Int>, _ new: [String], _ newRange: Range<Int>) -> [Op] {
        let n = oldRange.count
        let m = newRange.count
        if n == 0 { return newRange.map { Op.insert(new: $0) } }
        if m == 0 { return oldRange.map { Op.delete(old: $0) } }

        // table[i][j] = LCS length of old[i...] and new[j...], flattened.
        var table = [Int](repeating: 0, count: (n + 1) * (m + 1))
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                table[i * (m + 1) + j] = old[oldRange.lowerBound + i] == new[newRange.lowerBound + j]
                    ? table[(i + 1) * (m + 1) + j + 1] + 1
                    : max(table[(i + 1) * (m + 1) + j], table[i * (m + 1) + j + 1])
            }
        }
        var ops: [Op] = []
        var i = 0
        var j = 0
        while i < n, j < m {
            if old[oldRange.lowerBound + i] == new[newRange.lowerBound + j] {
                ops.append(.equal(old: oldRange.lowerBound + i, new: newRange.lowerBound + j))
                i += 1; j += 1
            } else if table[(i + 1) * (m + 1) + j] >= table[i * (m + 1) + j + 1] {
                ops.append(.delete(old: oldRange.lowerBound + i)); i += 1
            } else {
                ops.append(.insert(new: newRange.lowerBound + j)); j += 1
            }
        }
        while i < n { ops.append(.delete(old: oldRange.lowerBound + i)); i += 1 }
        while j < m { ops.append(.insert(new: newRange.lowerBound + j)); j += 1 }
        return ops
    }

    // MARK: Hunks

    private static func hunks(_ ops: [Op], oldLines: [String], newLines: [String], offset: Int) -> [DiffLine] {
        let changed = ops.indices.filter { if case .equal = ops[$0] { false } else { true } }
        guard !changed.isEmpty else { return [] }

        // Group changes whose context windows touch.
        var groups: [ClosedRange<Int>] = []
        for index in changed {
            let window = max(0, index - contextLines)...min(ops.count - 1, index + contextLines)
            if let last = groups.last, window.lowerBound <= last.upperBound + 1 {
                groups[groups.count - 1] = last.lowerBound...max(last.upperBound, window.upperBound)
            } else {
                groups.append(window)
            }
        }

        var lines: [DiffLine] = []
        for group in groups {
            let slice = ops[group]
            let oldStart = slice.lazy.compactMap { op -> Int? in
                switch op { case let .equal(old, _), let .delete(old): old; case .insert: nil }
            }.first
            let newStart = slice.lazy.compactMap { op -> Int? in
                switch op { case let .equal(_, new), let .insert(new): new; case .delete: nil }
            }.first
            let oldCount = slice.filter { if case .insert = $0 { false } else { true } }.count
            let newCount = slice.filter { if case .delete = $0 { false } else { true } }.count
            let oldHeader = (oldStart ?? Self.anchor(before: group.lowerBound, in: ops, old: true)) + offset + (oldCount == 0 ? 0 : 1)
            let newHeader = (newStart ?? Self.anchor(before: group.lowerBound, in: ops, old: false)) + offset + (newCount == 0 ? 0 : 1)
            lines.append(DiffLine(id: lines.count, kind: .hunk,
                                  text: "@@ -\(oldHeader),\(oldCount) +\(newHeader),\(newCount) @@",
                                  oldNumber: nil, newNumber: nil))
            for op in slice {
                switch op {
                case let .equal(old, new):
                    lines.append(DiffLine(id: lines.count, kind: .context, text: oldLines[old],
                                          oldNumber: old + 1 + offset, newNumber: new + 1 + offset))
                case let .delete(old):
                    lines.append(DiffLine(id: lines.count, kind: .removed, text: oldLines[old],
                                          oldNumber: old + 1 + offset, newNumber: nil))
                case let .insert(new):
                    lines.append(DiffLine(id: lines.count, kind: .added, text: newLines[new],
                                          oldNumber: nil, newNumber: new + 1 + offset))
                }
            }
        }
        return lines
    }

    /// For a hunk with no lines on one side, the 0-based line it follows (unified-diff convention).
    private static func anchor(before index: Int, in ops: [Op], old: Bool) -> Int {
        var count = 0
        for op in ops[..<index] {
            switch op {
            case .equal: count += 1
            case .delete: if old { count += 1 }
            case .insert: if !old { count += 1 }
            }
        }
        return count
    }
}
