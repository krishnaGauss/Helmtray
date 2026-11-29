import Foundation

/// One shell word after quote removal.
struct ShellWord: Equatable, Sendable {
    /// Unquoted text. Command substitutions are replaced by the placeholder `$(…)`.
    var value: String
    /// Any part of the word was single- or double-quoted.
    var isQuoted = false
    /// The word contained `$(…)`, backticks or `<(…)`.
    var hasSubstitution = false
}

/// An output/input redirection like `> out.txt` or `2>> log`.
struct ShellRedirect: Equatable, Sendable {
    let op: String
    let target: String

    /// `>`, `>>`, `&>`, `>|` (not `<`).
    var isOutput: Bool { op.contains(">") }
}

/// One simple command: everything between `;`, `&&`, `||`, `|`, `&` or a newline.
struct ShellSegment: Equatable, Sendable {
    /// All words except redirections, as written (env assignments and wrappers included).
    var words: [ShellWord] = []
    var redirects: [ShellRedirect] = []
    /// Leading `FOO=1` assignments.
    var assignments: [String] = []
    /// `sudo`, `env`, `command`, `xargs`, … in the order they wrap the real command.
    var wrappers: [String] = []
    /// Basename of the program actually run (`/bin/rm` → `rm`). A bare `env` / `sudo` is its own executable.
    var executable: String?
    /// Words after the executable.
    var arguments: [ShellWord] = []
    /// Normalized flags: combined short flags split (`-rf` → `-r`, `-f`) plus every flag as written
    /// (so single-dash long options like `find -delete` stay matchable); `--opt=value` → `--opt`.
    var flags: Set<String> = []
    /// Arguments after flags (and `--`), as written.
    var positionals: [String] = []
    /// Arguments that look like filesystem paths (incl. `--opt=<path>` values, redirect targets).
    var pathArguments: [String] = []
    /// Fed by a `|` from the previous segment.
    var isPipedInto = false
    /// Segments joined by `|` share an id.
    var pipelineID = 0
    /// 0 = top level, 1+ = inside `$(…)` / backticks / `sh -c`.
    var depth = 0
    var hasSubstitution = false

    /// First positional, e.g. `push` in `git push -f`.
    var subcommand: String? { positionals.first }

    /// The command from the executable on, words as written, e.g. `rm -rf dist` — used for prefix rules.
    var commandWords: [String] {
        guard let executable, let index = words.firstIndex(where: { Self.basename($0.value) == executable })
        else { return words.map(\.value) }
        return [executable] + words[(index + 1)...].map(\.value)
    }

    func hasFlag(_ names: String...) -> Bool { names.contains(where: flags.contains) }

    static func basename(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return path }
        return String(path[path.index(after: slash)...])
    }
}

/// A fully tokenized command line: every sub-command (nested substitutions included) in order.
struct ParsedShellCommand: Equatable, Sendable {
    var segments: [ShellSegment]
    var hasPipe: Bool
    var hasRedirect: Bool
    var hasSubstitution: Bool

    /// Segments that share a pipeline with `segment` and come before it.
    func upstream(of segment: ShellSegment) -> [ShellSegment] {
        guard segment.isPipedInto else { return [] }
        let index = segments.firstIndex(of: segment) ?? 0
        return segments[..<index].filter { $0.pipelineID == segment.pipelineID && $0.depth == segment.depth }
    }
}

/// Pure, quote-aware shell splitter. Not a full POSIX parser: it is built to *never under-report*
/// what a command line runs, so classification can score each sub-command on its own.
///
/// - Respects `'…'`, `"…"` and backslash escapes; operators inside quotes are literal text.
/// - Splits on unquoted `;`, `&&`, `||`, `|`, `&` and newlines; `(`/`)`/`{`/`}` groupings are flattened.
/// - Recursively extracts `$(…)`, backticks and `<(…)` / `>(…)`, plus `sh -c '<script>'` bodies.
/// - Skips heredoc bodies and `#` comments.
enum ShellCommandTokenizer {
    static let maxDepth = 4

    static let wrappers: Set<String> = [
        "sudo", "doas", "env", "command", "builtin", "exec", "nohup", "time", "nice", "xargs", "timeout",
    ]
    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "fish"]

    static func parse(_ command: String) -> ParsedShellCommand {
        var nextPipeline = 0
        var segments: [ShellSegment] = []
        parse(command, depth: 0, nextPipeline: &nextPipeline, into: &segments)
        return ParsedShellCommand(
            segments: segments,
            hasPipe: segments.contains(where: \.isPipedInto),
            hasRedirect: segments.contains { $0.redirects.contains(where: \.isOutput) },
            hasSubstitution: segments.contains(where: \.hasSubstitution)
        )
    }

    // MARK: Lexing

    private enum Token: Equatable {
        case word(ShellWord)
        case op(String)
        case redirect(String)
    }

    private struct Lexed {
        var tokens: [Token] = []
        var substitutions: [String] = []
    }

    private static func parse(_ command: String, depth: Int, nextPipeline: inout Int, into segments: inout [ShellSegment]) {
        guard depth <= maxDepth else { return }
        let lexed = lex(command)

        var current = ShellSegment()
        current.depth = depth
        current.pipelineID = nextPipeline
        var pendingRedirect: String?

        func flush(pipedNext: Bool) {
            if !current.words.isEmpty || !current.redirects.isEmpty {
                analyze(&current)
                segments.append(current)
            }
            let wasPipe = pipedNext
            if !wasPipe { nextPipeline += 1 }
            current = ShellSegment()
            current.depth = depth
            current.pipelineID = nextPipeline
            current.isPipedInto = wasPipe
        }

        for token in lexed.tokens {
            switch token {
            case let .word(word):
                if let op = pendingRedirect {
                    current.redirects.append(ShellRedirect(op: op, target: word.value))
                    pendingRedirect = nil
                } else {
                    current.words.append(word)
                }
                if word.hasSubstitution { current.hasSubstitution = true }
            case let .redirect(op):
                pendingRedirect = op
            case let .op(op):
                pendingRedirect = nil
                flush(pipedNext: op == "|")
            }
        }
        flush(pipedNext: false)

        // Nested command bodies are scored as their own segments.
        for inner in lexed.substitutions {
            parse(inner, depth: depth + 1, nextPipeline: &nextPipeline, into: &segments)
        }
        for segment in segments where segment.depth == depth {
            if let script = inlineShellScript(segment) {
                parse(script, depth: depth + 1, nextPipeline: &nextPipeline, into: &segments)
            }
        }
    }

    /// Body of `sh -c '<script>'` / `bash -lc "<script>"`.
    private static func inlineShellScript(_ segment: ShellSegment) -> String? {
        guard let executable = segment.executable, shells.contains(executable) else { return nil }
        let arguments = segment.arguments
        guard let index = arguments.firstIndex(where: { isShortFlagCluster($0.value) && $0.value.contains("c") }),
              index + 1 < arguments.count
        else { return nil }
        return arguments[index + 1].value
    }

    private static func lex(_ input: String) -> Lexed {
        let chars = Array(input)
        var result = Lexed()
        var word = ShellWord(value: "")
        var inWord = false
        var pendingHeredocs: [String] = []
        var i = 0

        func endWord() {
            if inWord { result.tokens.append(.word(word)) }
            word = ShellWord(value: "")
            inWord = false
        }

        func peek(_ offset: Int) -> Character? {
            i + offset < chars.count ? chars[i + offset] : nil
        }

        while i < chars.count {
            let c = chars[i]
            switch c {
            case " ", "\t":
                endWord()
                i += 1
            case "\n", "\r":
                endWord()
                result.tokens.append(.op(";"))
                i += 1
                for delimiter in pendingHeredocs {
                    skipHeredocBody(chars, from: &i, delimiter: delimiter)
                }
                pendingHeredocs.removeAll()
            case "#" where !inWord:
                while i < chars.count, chars[i] != "\n" { i += 1 }
            case "'":
                inWord = true
                word.isQuoted = true
                i += 1
                while i < chars.count, chars[i] != "'" {
                    word.value.append(chars[i])
                    i += 1
                }
                i += 1
            case "\"":
                inWord = true
                word.isQuoted = true
                i += 1
                while i < chars.count, chars[i] != "\"" {
                    if chars[i] == "\\", let next = peek(1), "\"\\$`\n".contains(next) {
                        if next != "\n" { word.value.append(next) }
                        i += 2
                    } else if chars[i] == "$", peek(1) == "(" {
                        result.substitutions.append(extractParenthesized(chars, from: &i, openerLength: 2))
                        word.value += "$(…)"
                        word.hasSubstitution = true
                    } else if chars[i] == "`" {
                        result.substitutions.append(extractBackticks(chars, from: &i))
                        word.value += "$(…)"
                        word.hasSubstitution = true
                    } else {
                        word.value.append(chars[i])
                        i += 1
                    }
                }
                i += 1
            case "\\":
                inWord = true
                if let next = peek(1), next != "\n" { word.value.append(next) }
                i += 2
            case "$" where peek(1) == "(":
                inWord = true
                result.substitutions.append(extractParenthesized(chars, from: &i, openerLength: 2))
                word.value += "$(…)"
                word.hasSubstitution = true
            case "`":
                inWord = true
                result.substitutions.append(extractBackticks(chars, from: &i))
                word.value += "$(…)"
                word.hasSubstitution = true
            case "<" where peek(1) == "(" && !inWord,
                 ">" where peek(1) == "(" && !inWord:
                inWord = true
                result.substitutions.append(extractParenthesized(chars, from: &i, openerLength: 2))
                word.value += "$(…)"
                word.hasSubstitution = true
            case "&":
                if peek(1) == "&" {
                    endWord(); result.tokens.append(.op("&&")); i += 2
                } else if peek(1) == ">" {
                    endWord()
                    let op = peek(2) == ">" ? "&>>" : "&>"
                    result.tokens.append(.redirect(op)); i += op.count
                } else {
                    endWord(); result.tokens.append(.op("&")); i += 1
                }
            case "|":
                endWord()
                if peek(1) == "|" {
                    result.tokens.append(.op("||")); i += 2
                } else {
                    result.tokens.append(.op("|")); i += peek(1) == "&" ? 2 : 1
                }
            case ";":
                endWord(); result.tokens.append(.op(";")); i += peek(1) == ";" ? 2 : 1
            case "(", ")":
                endWord(); result.tokens.append(.op(";")); i += 1
            case "{" where !inWord && peek(1)?.isWhitespace != false,
                 "}" where !inWord && (peek(1)?.isWhitespace ?? true || peek(1) == ";"):
                // Groupings are flattened; `{}` (as in `find -exec … {} \;`) stays a word.
                endWord(); result.tokens.append(.op(";")); i += 1
            case ">", "<":
                // `2>` / `2>>`: a bare fd number glued to the operator is part of the redirect.
                if inWord, !word.isQuoted, !word.value.isEmpty, word.value.allSatisfy(\.isNumber) {
                    word = ShellWord(value: "")
                    inWord = false
                } else {
                    endWord()
                }
                var op = String(c)
                i += 1
                while let next = peek(0), next == ">" || next == "<" || (next == "|" && op == ">") || next == "&" {
                    op.append(next)
                    i += 1
                }
                if op == "<<" || op == "<<-" {
                    pendingHeredocs.append(readHeredocDelimiter(chars, from: &i))
                    continue
                }
                if op.hasSuffix("&") {
                    // `>&2` / `2>&1`: duplicates a descriptor; the next word is an fd, not a file.
                    while let next = peek(0), next.isNumber || next == "-" { i += 1 }
                    continue
                }
                result.tokens.append(.redirect(op))
            default:
                inWord = true
                word.value.append(c)
                i += 1
            }
        }
        endWord()
        return result
    }

    /// Reads `$(…)` / `<(…)` starting at the `$`/`<`, honoring nested parens and quotes.
    private static func extractParenthesized(_ chars: [Character], from i: inout Int, openerLength: Int) -> String {
        i += openerLength
        var depth = 1
        var body = ""
        while i < chars.count {
            let c = chars[i]
            if c == "'" || c == "\"" {
                body.append(c)
                i += 1
                while i < chars.count, chars[i] != c {
                    if c == "\"", chars[i] == "\\", i + 1 < chars.count {
                        body.append(chars[i]); i += 1
                    }
                    body.append(chars[i]); i += 1
                }
                if i < chars.count { body.append(chars[i]); i += 1 }
                continue
            }
            if c == "\\", i + 1 < chars.count {
                body.append(c); body.append(chars[i + 1]); i += 2
                continue
            }
            if c == "(" { depth += 1 }
            if c == ")" {
                depth -= 1
                if depth == 0 { i += 1; break }
            }
            body.append(c)
            i += 1
        }
        return body
    }

    private static func extractBackticks(_ chars: [Character], from i: inout Int) -> String {
        i += 1
        var body = ""
        while i < chars.count, chars[i] != "`" {
            if chars[i] == "\\", i + 1 < chars.count {
                body.append(chars[i + 1]); i += 2
                continue
            }
            body.append(chars[i]); i += 1
        }
        i += 1
        return body
    }

    /// Reads a heredoc delimiter word (`EOF`, `'EOF'`, `"EOF"`) after `<<`.
    private static func readHeredocDelimiter(_ chars: [Character], from i: inout Int) -> String {
        while i < chars.count, chars[i] == " " || chars[i] == "\t" { i += 1 }
        var delimiter = ""
        while i < chars.count, !" \t\n;|&<>".contains(chars[i]) {
            if !"'\"\\".contains(chars[i]) { delimiter.append(chars[i]) }
            i += 1
        }
        return delimiter
    }

    /// Skips heredoc body lines (starting at `i`, just after a newline) through the delimiter line.
    private static func skipHeredocBody(_ chars: [Character], from i: inout Int, delimiter: String) {
        while i < chars.count {
            let end = chars[i...].firstIndex(of: "\n") ?? chars.count
            let line = String(chars[i..<end]).trimmingCharacters(in: .whitespaces)
            i = min(end + 1, chars.count)
            if line == delimiter { return }
        }
    }

    // MARK: Segment analysis

    private static func isAssignment(_ word: ShellWord) -> Bool {
        guard let eq = word.value.firstIndex(of: "="), eq != word.value.startIndex else { return false }
        let name = word.value[..<eq]
        guard let first = name.first, first.isLetter || first == "_" else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    static func isShortFlagCluster(_ value: String) -> Bool {
        value.count >= 2 && value.hasPrefix("-") && !value.hasPrefix("--") && value.dropFirst().allSatisfy(\.isLetter)
    }

    /// Wrapper options that take a value (`sudo -u root`, `xargs -I {}`, `nice -n 5`).
    private static let wrapperOptionsWithValue: [String: Set<String>] = [
        "sudo": ["-u", "-g", "-h", "-p", "-C", "-U", "-r", "-t", "-D"],
        "doas": ["-u", "-C"],
        "env": ["-u", "-S", "-P", "-C"],
        "nice": ["-n"],
        "xargs": ["-I", "-n", "-P", "-L", "-d", "-E", "-s", "-J", "-R", "-S"],
        "timeout": ["-s", "-k", "--signal", "--kill-after"],
    ]

    private static func analyze(_ segment: inout ShellSegment) {
        var remaining = ArraySlice(segment.words)

        while let first = remaining.first, isAssignment(first) {
            segment.assignments.append(first.value)
            remaining = remaining.dropFirst()
        }
        while let first = remaining.first, wrappers.contains(ShellSegment.basename(first.value)) {
            let wrapper = ShellSegment.basename(first.value)
            segment.wrappers.append(wrapper)
            remaining = remaining.dropFirst()
            let withValue = wrapperOptionsWithValue[wrapper] ?? []
            while let option = remaining.first, option.value.hasPrefix("-") || (wrapper == "env" && isAssignment(option)) {
                remaining = remaining.dropFirst()
                if isAssignment(option) { segment.assignments.append(option.value) }
                if option.value == "--" { break }
                if withValue.contains(option.value) { remaining = remaining.dropFirst() }
            }
            if wrapper == "timeout", let duration = remaining.first, duration.value.first?.isNumber == true {
                remaining = remaining.dropFirst()
            }
            while let first = remaining.first, isAssignment(first) {
                segment.assignments.append(first.value)
                remaining = remaining.dropFirst()
            }
        }

        if let first = remaining.first {
            segment.executable = ShellSegment.basename(first.value)
            segment.arguments = Array(remaining.dropFirst())
        } else {
            segment.executable = segment.wrappers.last
        }

        var flagsDone = false
        var skipNext = false
        let isGit = segment.executable == "git"
        for argument in segment.arguments {
            let value = argument.value
            if skipNext {
                skipNext = false
                continue
            }
            if !flagsDone, value == "--" {
                flagsDone = true
                continue
            }
            if !flagsDone, value.count > 1, value.hasPrefix("-") {
                if value.hasPrefix("--") {
                    let name = value.split(separator: "=", maxSplits: 1).first.map(String.init) ?? value
                    segment.flags.insert(name)
                    if let eq = value.firstIndex(of: "=") {
                        let optionValue = String(value[value.index(after: eq)...])
                        if looksLikePath(optionValue) { segment.pathArguments.append(optionValue) }
                    }
                } else {
                    segment.flags.insert(value)
                    if isShortFlagCluster(value) {
                        for letter in value.dropFirst() { segment.flags.insert("-\(letter)") }
                    } else if let letter = value.dropFirst().first {
                        segment.flags.insert("-\(letter)")
                    }
                }
                // `git -C <dir>` / `git -c key=value` take a value before the subcommand.
                if isGit, segment.positionals.isEmpty, value == "-C" || value == "-c" { skipNext = true }
                continue
            }
            segment.positionals.append(value)
            if !argument.hasSubstitution, looksLikePath(value) { segment.pathArguments.append(value) }
        }

        // `echo`/`printf` print their arguments; quoted text there is a message, not a path.
        if let executable = segment.executable, ["echo", "printf"].contains(executable) {
            segment.pathArguments = []
        }
        for redirect in segment.redirects where redirect.op != "<<<" && !redirect.target.isEmpty
            && !redirect.target.contains(where: \.isWhitespace) {
            segment.pathArguments.append(redirect.target)
        }
    }

    /// Single token, not a URL, and shaped like a path or file name.
    static func looksLikePath(_ value: String) -> Bool {
        guard !value.isEmpty, value != "-", !value.contains(where: \.isWhitespace), !value.contains("://"),
              !value.contains("$(…)")
        else { return false }
        return value.contains("/") || value.hasPrefix(".") || value.hasPrefix("~") || value.contains(".")
            || RiskPatterns.secretFileNames.contains(value)
    }

    // MARK: Paths

    /// Absolute, dot-collapsed path for a token: expands `~` and `$HOME`, resolves relative paths
    /// against `cwd` via `URL(fileURLWithPath:relativeTo:).standardizedFileURL`.
    static func resolve(_ path: String, cwd: String, home: String) -> String {
        var expanded = path
        if expanded == "~" {
            expanded = home
        } else if expanded.hasPrefix("~/") {
            expanded = home + expanded.dropFirst()
        }
        expanded = expanded.replacingOccurrences(of: "${HOME}", with: home).replacingOccurrences(of: "$HOME", with: home)
        let base = URL(fileURLWithPath: cwd, isDirectory: true)
        return URL(fileURLWithPath: expanded, relativeTo: base).absoluteURL.standardizedFileURL.path
    }

    static func isInside(_ path: String, root: String) -> Bool {
        let normalizedRoot = root.count > 1 && root.hasSuffix("/") ? String(root.dropLast()) : root
        return path == normalizedRoot || path.hasPrefix(normalizedRoot == "/" ? "/" : normalizedRoot + "/")
    }
}
