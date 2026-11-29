import Foundation

/// Where a tool call runs: paths are resolved against `cwd` and scoped to `repoRoot`.
struct RiskContext: Equatable, Sendable {
    var cwd: String
    /// Git worktree root; `nil` outside a repo, in which case `cwd` is the scope.
    var repoRoot: String?
    var home: String = NSHomeDirectory()

    var scopeRoot: String { repoRoot ?? cwd }

    /// Looks up the enclosing Git checkout of `cwd`.
    static func detect(cwd: String, home: String = NSHomeDirectory()) -> RiskContext {
        RiskContext(cwd: cwd, repoRoot: RepoLocator.locate(from: cwd)?.worktreeRoot, home: home)
    }
}

/// Classifies agent actions into low / medium / high with readable reasons.
protocol RiskClassifying: Sendable {
    func assess(_ tool: ToolInvocation, context: RiskContext) -> RiskAssessment
    func assessSkillShell(command: String, context: RiskContext) -> RiskAssessment
    func assessElicitation(_ request: ElicitationRequest) -> RiskAssessment
}

/// Static lists the classifier matches against.
enum RiskPatterns {
    static let secretFileNames: Set<String> = [
        ".env", "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa", ".netrc", ".pgpass", ".npmrc", ".pypirc",
        "credentials", "credentials.json", "secrets.json", "service-account.json",
    ]
    static let secretExtensions: Set<String> = ["pem", "key", "p12", "pfx", "keystore", "jks"]
    /// `.env.example` & co. are documentation, not secrets.
    static let envTemplates: Set<String> = [".env.example", ".env.sample", ".env.template", ".env.dist"]
    /// Home-relative directories that hold credentials.
    static let secretDirectories = [".ssh", ".aws", ".kube", ".gnupg", ".docker", ".config/gcloud", ".azure"]
    /// Home-relative global dotfiles an agent should never rewrite silently.
    static let globalDotfiles = [
        ".zshrc", ".zprofile", ".zshenv", ".bashrc", ".bash_profile", ".profile", ".gitconfig",
        ".claude/settings.json", ".claude.json", ".config/fish/config.fish",
    ]
    /// Repo files whose changes deserve a second look.
    static let sensitiveConfigNames: Set<String> = [
        "Dockerfile", "docker-compose.yml", "docker-compose.yaml", "compose.yaml", "package.json", "Makefile",
        "Package.swift", "Cargo.toml", "pyproject.toml", "requirements.txt", "Gemfile", "go.mod", ".gitlab-ci.yml",
        "Jenkinsfile", ".npmrc", "vercel.json", "netlify.toml", "fly.toml",
    ]
    static let readOnlyCommands: Set<String> = [
        "ls", "pwd", "rg", "grep", "egrep", "fgrep", "cat", "head", "tail", "wc", "echo", "printf", "which", "type",
        "file", "stat", "du", "df", "tree", "less", "more", "sort", "uniq", "diff", "cut", "tr", "jq", "date",
        "whoami", "uname", "true", "false", "test", "[", "basename", "dirname", "realpath", "readlink", "column",
        "nl", "fd", "ag", "bat", "cmp", "comm", "hostname", "sw_vers", "id", "lsof", "ps", "top", "md5", "shasum",
    ]
    static let readOnlyGit: Set<String> = [
        "status", "diff", "log", "show", "rev-parse", "blame", "ls-files", "describe", "shortlog", "grep",
        "reflog", "ls-tree", "cat-file", "merge-base", "whatchanged",
    ]
    static let interpreters: Set<String> = [
        "python", "python3", "python2", "node", "ruby", "perl", "php", "deno", "bun", "osascript", "lua",
    ]
    static let inlineCodeFlags: Set<String> = ["-c", "-e", "--eval", "-E", "-r", "-p"]
    static let networkHints = [
        "http://", "https://", "socket", "urllib", "requests", "http.client", "httpx", "fetch(", "require('http",
        "require(\"http", "require('net", "require(\"net", "net.connect", "child_process", "subprocess", "os.system",
        "Net::HTTP", "LWP", "open-uri", "curl", "wget", "XMLHttpRequest", "axios", "smtplib", "ftplib", "paramiko",
    ]
    static let sensitiveCodeHints = [
        ".env", ".ssh", ".aws", ".kube", ".gnupg", "id_rsa", "id_ed25519", "/etc/passwd", "/etc/shadow",
        "os.environ", "process.env", "ENV[", "Keychain", "keychain",
    ]
    static let mcpMutatingVerbs = [
        "create", "update", "delete", "write", "exec", "remove", "send", "post", "push", "insert", "drop", "run",
        "execute", "modify", "edit", "set", "merge", "deploy", "publish", "upload", "move", "rename", "archive",
        "close", "comment", "reply", "invite", "approve", "transfer", "pay", "kill", "stop", "start", "restart",
    ]
}

/// Deterministic 3-tier classifier. Pure: no IO beyond what the caller resolved into `RiskContext`,
/// well under 1 ms for typical commands.
struct RiskClassifierService: RiskClassifying {
    var rules: RiskRuleSet = .empty

    // MARK: Entry points

    func assess(_ tool: ToolInvocation, context: RiskContext) -> RiskAssessment {
        switch tool {
        case let .bash(command, _):
            return assessBash(command, context: context)
        case let .edit(path, _, _), let .write(path, _):
            return assessWrite(path: path, context: context, isNewFile: { if case .write = tool { true } else { false } }())
        case let .read(path):
            return assessRead(paths: [path], context: context)
        case let .mcp(name, argumentsJSON):
            return assessMCP(name: name, argumentsJSON: argumentsJSON)
        case let .other(name, _, paths):
            return assessOther(name: name, paths: paths, context: context)
        }
    }

    func assessSkillShell(command: String, context: RiskContext) -> RiskAssessment {
        let inner = assessBash(command, context: context)
        let reasons = ["MCP skill shell command"] + (inner.level == .high ? inner.reasons : [])
        return RiskAssessment.combine([RiskAssessment(level: .high, reasons: reasons)])
    }

    func assessElicitation(_ request: ElicitationRequest) -> RiskAssessment {
        switch request.mode {
        case .form: RiskAssessment(level: .medium, reasons: ["MCP elicitation"])
        case .url: RiskAssessment(level: .medium, reasons: ["Opens \(request.urlHost ?? "external URL")"])
        }
    }

    // MARK: Bash

    func assessBash(_ command: String, context: RiskContext) -> RiskAssessment {
        let parsed = ShellCommandTokenizer.parse(command)
        guard !parsed.segments.isEmpty else { return .low }
        let findings = parsed.segments.map { assessSegment($0, in: parsed, context: context) }
        return RiskAssessment.combine(findings)
    }

    private func assessSegment(_ segment: ShellSegment, in parsed: ParsedShellCommand, context: RiskContext) -> RiskAssessment {
        guard let executable = segment.executable else { return pathFindings(segment, context: context) }
        var command: [RiskAssessment] = []
        func high(_ reason: String) { command.append(RiskAssessment(level: .high, reasons: [reason])) }
        func medium(_ reason: String) { command.append(RiskAssessment(level: .medium, reasons: [reason])) }

        if segment.wrappers.contains("sudo") || segment.wrappers.contains("doas") || executable == "sudo" {
            high("sudo")
        }

        let upstream = parsed.upstream(of: segment)
        let upstreamExecutables = Set(upstream.compactMap(\.executable))

        switch executable {
        case "rm", "rmdir", "unlink", "srm", "shred":
            let recursive = segment.hasFlag("-r", "-R", "--recursive")
            let force = segment.hasFlag("-f", "--force")
            if recursive || force || executable == "shred" || executable == "srm" {
                let shown = [recursive ? "r" : "", force ? "f" : ""].joined()
                high(shown.isEmpty ? "Destructive \(executable)" : "Destructive rm -\(shown)")
            } else {
                medium("Deletes files")
            }
        case "git":
            assessGit(segment, high: high, medium: medium)
        case "terraform", "tofu":
            if segment.subcommand == "destroy" || segment.hasFlag("-destroy") { high("terraform destroy") }
            else if ["apply", "import", "state", "taint"].contains(segment.subcommand ?? "") { medium("terraform \(segment.subcommand ?? "")") }
            else { medium("Runs terraform") }
        case "kubectl", "oc":
            if ["delete", "drain", "replace"].contains(segment.subcommand ?? "") { high("kubectl \(segment.subcommand ?? "")") }
            else if ["get", "describe", "logs", "top", "explain", "version"].contains(segment.subcommand ?? "") { medium("kubectl \(segment.subcommand ?? "")") }
            else { medium("Runs kubectl") }
        case "helm":
            if ["uninstall", "delete", "rollback"].contains(segment.subcommand ?? "") { high("helm \(segment.subcommand ?? "")") }
            else { medium("Runs helm") }
        case "security":
            high("Accesses macOS Keychain")
        case "printenv", "env", "export", "set", "declare", "compgen":
            // Bare `env` / `printenv` / `export -p` / `set` dump every variable (API keys included).
            if executable == "printenv" || executable == "env" || executable == "compgen"
                || (segment.positionals.isEmpty && (executable != "set" || segment.flags.isEmpty)) {
                high("Reads environment secrets")
            } else if executable == "set" {
                command.append(.low) // `set -euo pipefail`
            } else {
                medium("Changes environment")
            }
        case "eval":
            high("eval")
        case "source", ".":
            medium("Sources a script")
        case "nc", "netcat", "ncat", "socat", "telnet":
            high("Raw network socket (\(executable))")
        case "curl", "wget", "http", "https", "xh":
            if isUpload(segment) { high("Uploads data (\(executable))") }
            else { medium("Network request (\(executable))") }
        case "scp", "rsync", "sftp", "ftp":
            medium("Copies files over the network (\(executable))")
        case "ssh":
            medium("Remote shell (ssh)")
        case "chmod":
            if segment.positionals.contains(where: { ["777", "0777", "a+rwx", "ugo+rwx", "o+w", "a+w"].contains($0) }) {
                high("chmod 777")
            } else { medium("Changes permissions") }
        case "chown", "chgrp":
            medium("Changes ownership")
        case "osascript":
            high("osascript")
        case "launchctl":
            high("launchctl")
        case "dd":
            high("Raw disk write (dd)")
        case "diskutil", "fdisk", "gpt":
            high("Disk utility (\(executable))")
        case "shutdown", "reboot", "halt", "killall", "pkill":
            high(executable)
        case "crontab", "defaults", "pmset", "systemsetup", "networksetup", "csrutil", "spctl", "tccutil", "dscl", "nvram":
            high("System setting (\(executable))")
        case "find":
            if segment.hasFlag("-delete") { high("find -delete") }
            else if segment.hasFlag("-exec", "-execdir", "-ok", "-okdir") {
                if segment.positionals.contains(where: { ["rm", "shred", "unlink"].contains($0) }) { high("find -exec rm") }
                else { medium("find -exec") }
            }
        case "xargs":
            medium("xargs")
        case "sed", "gsed":
            if segment.hasFlag("-i", "--in-place") { medium("In-place edit (\(executable))") }
        default:
            break
        }

        if executable.hasPrefix("mkfs") || executable == "newfs" { high("Formats a filesystem (\(executable))") }

        // Download / decode piped into a shell.
        if ShellCommandTokenizer.shells.contains(executable) || ["python", "python3", "node", "ruby", "perl"].contains(executable),
           segment.isPipedInto {
            if !upstreamExecutables.isDisjoint(with: ["curl", "wget"]) { high("Pipes download into \(executable)") }
            else if upstream.contains(where: { $0.executable == "base64" && $0.hasFlag("-d", "-D", "--decode") }) {
                high("Decodes base64 into \(executable)")
            } else if segment.arguments.isEmpty || segment.hasFlag("-s") {
                high("Pipes into \(executable)")
            }
        }
        if ShellCommandTokenizer.shells.contains(executable), segment.hasSubstitution,
           parsed.segments.contains(where: { $0.depth > segment.depth && ["curl", "wget"].contains($0.executable ?? "") }) {
            high("Runs downloaded script")
        }

        if PatternsSQL.isDestructive(segment) { high(PatternsSQL.reason(segment)) }

        // Inline interpreters: escalate when the code touches secrets or the network.
        if RiskPatterns.interpreters.contains(executable), executable != "osascript", let code = inlineCode(segment) {
            if let hint = RiskPatterns.sensitiveCodeHints.first(where: code.contains) {
                high("Inline \(executable) touches \(hint)")
            } else if RiskPatterns.networkHints.contains(where: code.contains) {
                high("Inline \(executable) uses network")
            } else {
                medium("Inline \(executable) code")
            }
        }

        if command.isEmpty {
            command.append(baseline(segment, executable: executable))
        }

        if segment.redirects.contains(where: { $0.isOutput && !Self.isDevice($0.target) }) {
            command.append(RiskAssessment(level: .medium, reasons: ["Writes to file"]))
        }

        // User safe-overrides cap command findings (never path findings) at medium.
        if let rule = matchingSafePrefix(segment) {
            command = command.map { finding in
                finding.level == .high ? RiskAssessment(level: .medium, reasons: ["Allowed by risk-rules.json (\(rule))"]) : finding
            }
        }

        var findings = command
        findings.append(pathFindings(segment, context: context))
        return RiskAssessment.combine(findings)
    }

    private func assessGit(_ segment: ShellSegment, high: (String) -> Void, medium: (String) -> Void) {
        let sub = segment.subcommand ?? ""
        switch sub {
        case "push":
            if segment.hasFlag("-f", "--force", "--force-with-lease", "--force-if-includes", "--mirror", "--delete", "-d")
                || segment.positionals.dropFirst().contains(where: { $0.hasPrefix("+") || $0.hasPrefix(":") }) {
                high(segment.hasFlag("--delete", "-d") ? "Deletes remote branch" : "Force push")
            } else {
                medium("git push")
            }
        case "reset":
            if segment.hasFlag("--hard", "--merge", "--keep") { high("git reset --hard") } else { medium("git reset") }
        case "clean":
            if segment.hasFlag("-f", "--force") { high("git clean -f") } else { medium("git clean") }
        case "checkout", "restore":
            if segment.positionals.contains(".") || segment.hasFlag("-f", "--force") || segment.positionals.contains("--") {
                medium("Discards local changes")
            } else { medium("git \(sub)") }
        case "branch":
            if segment.hasFlag("-D", "--delete", "-d", "-M", "-m") { medium("Deletes or renames a branch") }
            else if segment.positionals.count <= 1 { break }
            else { medium("git branch") }
        case "stash":
            if ["drop", "clear"].contains(segment.positionals.dropFirst().first ?? "") { high("Drops stashed work") }
            else { medium("git stash") }
        case "filter-branch", "filter-repo":
            high("Rewrites history (\(sub))")
        case "rebase", "commit", "merge", "cherry-pick", "revert", "tag", "pull", "fetch", "am", "apply", "mv", "rm",
             "add", "switch", "worktree", "submodule", "config", "remote", "init", "clone", "gc", "prune", "update-ref":
            if sub == "config", segment.hasFlag("--global", "--system") { high("Changes global git config") }
            else if sub == "remote", segment.positionals.count <= 1 || segment.hasFlag("-v") { break }
            else { medium("git \(sub)") }
        default:
            if !RiskPatterns.readOnlyGit.contains(sub) { medium(sub.isEmpty ? "Runs git" : "git \(sub)") }
        }
    }

    /// Low for read-only / test commands, medium (with a reason) for anything else with side effects.
    private func baseline(_ segment: ShellSegment, executable: String) -> RiskAssessment {
        if RiskPatterns.readOnlyCommands.contains(executable) { return .low }
        if executable == "git" { return .low } // reached only for read-only git subcommands
        if executable == "find" || executable == "cd" || executable == "pushd" || executable == "popd" { return .low }
        if Self.isTestOrBuild(segment, executable: executable) { return .low }
        if executable == "sed" || executable == "awk" { return .low }
        let sub = segment.subcommand
        let reason: String = switch executable {
        case "npm", "pnpm", "yarn", "bun", "pip", "pip3", "uv", "poetry", "gem", "cargo", "go", "brew", "port", "apt", "apt-get", "pod", "composer":
            ["install", "i", "add", "update", "upgrade", "remove", "uninstall", "ci", "sync", "get"].contains(sub ?? "")
                ? "Installs packages (\(executable))" : "Runs \(executable)\(sub.map { " \($0)" } ?? "")"
        case "docker", "podman", "docker-compose", "colima":
            "Runs \(executable)\(sub.map { " \($0)" } ?? "")"
        case "mv", "cp", "ln", "touch", "mkdir", "tee", "truncate", "install":
            "Writes files (\(executable))"
        case "kill":
            "Stops a process"
        case "open":
            "Opens an app or URL"
        default:
            "Runs \(executable)"
        }
        return RiskAssessment(level: .medium, reasons: [reason])
    }

    static func isTestOrBuild(_ segment: ShellSegment, executable: String) -> Bool {
        let sub = segment.subcommand ?? ""
        let next = segment.positionals.dropFirst().first ?? ""
        switch executable {
        case "swift": return ["test", "build"].contains(sub)
        case "pytest", "jest", "vitest", "tsc", "mocha", "rspec", "phpunit", "eslint", "prettier", "ruff", "mypy",
             "swiftlint", "swiftformat", "xcpretty", "tox", "nox":
            return !segment.hasFlag("--fix", "--write", "-w") || executable == "pytest"
        case "npm", "pnpm", "yarn", "bun":
            return sub == "test" || sub == "t" || (sub == "run" && ["test", "lint", "build", "typecheck", "check"].contains(next))
                || (executable != "npm" && ["lint", "build", "typecheck"].contains(sub))
        case "cargo": return ["test", "build", "check", "clippy"].contains(sub)
        case "go": return ["test", "build", "vet", "list", "version", "env"].contains(sub)
        case "make": return ["test", "check", "lint", "build"].contains(sub)
        case "python", "python3": return segment.flags.contains("-m") && ["pytest", "unittest", "mypy"].contains(sub)
        case "xcodebuild": return segment.positionals.contains(where: { ["test", "build"].contains($0) })
        case "gradle", "./gradlew", "gradlew", "mvn": return segment.positionals.contains(where: { ["test", "build", "check"].contains($0) })
        default: return false
        }
    }

    private func isUpload(_ segment: ShellSegment) -> Bool {
        if segment.hasFlag("-F", "--form", "-T", "--upload-file") { return true }
        // `-d @file` / `--data-binary @file` send a file's contents.
        let words = segment.arguments.map(\.value)
        for (index, word) in words.enumerated() {
            let dataFlags = ["-d", "--data", "--data-binary", "--data-raw", "--data-urlencode", "--json", "--post-file", "--body-file"]
            if let flag = dataFlags.first(where: { word == $0 || word.hasPrefix($0 + "=") }) {
                let value = word == flag ? (index + 1 < words.count ? words[index + 1] : "") : String(word.dropFirst(flag.count + 1))
                if value.hasPrefix("@") || flag == "--post-file" || flag == "--body-file" { return true }
            } else if word.hasPrefix("-d@") {
                return true
            }
        }
        return false
    }

    /// The code string after `-c` / `-e` / `--eval`.
    private func inlineCode(_ segment: ShellSegment) -> String? {
        let words = segment.arguments.map(\.value)
        for (index, word) in words.enumerated() {
            let isCodeFlag = RiskPatterns.inlineCodeFlags.contains(word)
                || (ShellCommandTokenizer.isShortFlagCluster(word) && (word.hasSuffix("c") || word.hasSuffix("e")))
            if isCodeFlag, index + 1 < words.count { return words[index + 1] }
        }
        return nil
    }

    private func matchingSafePrefix(_ segment: ShellSegment) -> String? {
        let words = segment.commandWords
        return rules.safeCommandPrefixes.first { rule in
            let ruleWords = rule.split(whereSeparator: \.isWhitespace).map(String.init)
            return !ruleWords.isEmpty && words.count >= ruleWords.count && Array(words.prefix(ruleWords.count)) == ruleWords
        }
    }

    private static func isDevice(_ path: String) -> Bool {
        path.hasPrefix("/dev/") || path.hasPrefix("&")
    }

    // MARK: Paths

    /// Commands whose every path argument is modified.
    private static let modifyingCommands: Set<String> = [
        "rm", "rmdir", "unlink", "shred", "srm", "mv", "touch", "mkdir", "tee", "truncate", "chmod", "chown", "chgrp",
    ]
    /// Commands that only modify their last path argument (the destination).
    private static let copyingCommands: Set<String> = ["cp", "ln", "install", "rsync", "ditto"]

    /// Findings from every path argument: secrets, custom protected paths, global dotfiles, and
    /// paths outside the repo (`.high` when written, `.medium` when only read).
    private func pathFindings(_ segment: ShellSegment, context: RiskContext) -> RiskAssessment {
        let executable = segment.executable ?? ""
        let positionalPaths = segment.positionals.filter(ShellCommandTokenizer.looksLikePath)
        var writeTargets = Set(segment.redirects.filter(\.isOutput).map(\.target))
        if Self.modifyingCommands.contains(executable) {
            writeTargets.formUnion(positionalPaths)
        } else if Self.copyingCommands.contains(executable), let destination = positionalPaths.last {
            writeTargets.insert(destination)
        } else if ["sed", "gsed"].contains(executable), segment.hasFlag("-i", "--in-place") {
            writeTargets.formUnion(positionalPaths)
        }

        var findings: [RiskAssessment] = []
        for raw in segment.pathArguments {
            let resolved = ShellCommandTokenizer.resolve(raw, cwd: context.cwd, home: context.home)
            let isWrite = writeTargets.contains(raw)
            findings.append(assessPath(raw: raw, resolved: resolved, context: context, writing: isWrite))
            guard !Self.isDevice(raw), !Self.isTemporary(resolved),
                  !ShellCommandTokenizer.isInside(resolved, root: context.scopeRoot)
            else { continue }
            findings.append(isWrite
                ? RiskAssessment(level: .high, reasons: ["Writes outside repo"])
                : RiskAssessment(level: .medium, reasons: ["Outside repo"]))
        }
        return RiskAssessment.combine(findings)
    }

    private static func isTemporary(_ path: String) -> Bool {
        let temp = NSTemporaryDirectory()
        return ["/tmp", "/private/tmp", "/var/folders", "/private/var/folders"].contains { ShellCommandTokenizer.isInside(path, root: $0) }
            || (!temp.isEmpty && ShellCommandTokenizer.isInside(path, root: temp))
    }

    /// Secret / protected / dotfile checks for one path. Never returns below `.low`.
    func assessPath(raw: String, resolved: String, context: RiskContext, writing: Bool) -> RiskAssessment {
        var findings: [RiskAssessment] = []
        if let secret = secretName(raw: raw, resolved: resolved, home: context.home) {
            findings.append(RiskAssessment(level: .high, reasons: ["Touches \(secret)"]))
        }
        if writing, let dotfile = RiskPatterns.globalDotfiles.first(where: { resolved == context.home + "/" + $0 }) {
            findings.append(RiskAssessment(level: .high, reasons: ["Modifies ~/\(dotfile)"]))
        }
        if isCustomProtected(raw: raw, resolved: resolved, context: context) {
            findings.append(RiskAssessment(level: .high, reasons: ["Custom protected path"]))
        }
        return RiskAssessment.combine(findings)
    }

    /// The secret a path refers to (`.env.production`, `~/.ssh`, `server.pem`), if any.
    func secretName(raw: String, resolved: String, home: String) -> String? {
        let name = (resolved as NSString).lastPathComponent
        let rawName = (raw as NSString).lastPathComponent
        for candidate in [name, rawName] where !candidate.isEmpty {
            if RiskPatterns.envTemplates.contains(candidate) { continue }
            if candidate == ".env" || candidate.hasPrefix(".env.") || candidate.hasSuffix(".env") {
                return candidate
            }
            if RiskPatterns.secretFileNames.contains(candidate) && candidate != "credentials" { return candidate }
            if candidate.hasPrefix("id_rsa") || candidate.hasPrefix("id_ed25519") || candidate.hasPrefix("id_ecdsa") { return candidate }
            let ext = (candidate as NSString).pathExtension.lowercased()
            if RiskPatterns.secretExtensions.contains(ext) { return candidate }
        }
        for directory in RiskPatterns.secretDirectories {
            let absolute = home + "/" + directory
            if ShellCommandTokenizer.isInside(resolved, root: absolute) || raw.contains("/\(directory)/") || raw.hasSuffix("/\(directory)") {
                return "~/\(directory)"
            }
        }
        if name == "credentials", resolved.contains("/.aws/") { return "~/.aws" }
        if resolved.hasPrefix("/Library/Keychains") || resolved.contains("/Library/Keychains/") { return "Keychain" }
        return nil
    }

    private func isCustomProtected(raw: String, resolved: String, context: RiskContext) -> Bool {
        guard !rules.extraHighRiskPaths.isEmpty else { return false }
        let root = context.scopeRoot
        let relative = ShellCommandTokenizer.isInside(resolved, root: root) ? String(String(resolved.dropFirst(root.count)).trimmingPrefix("/")) : resolved
        return rules.extraHighRiskPaths.contains { pattern in
            !pattern.isEmpty && (relative.contains(pattern) || raw.contains(pattern) || resolved.contains(pattern)
                || (pattern.hasSuffix("/") && (relative + "/").hasPrefix(pattern)))
        }
    }

    // MARK: File tools

    private func assessWrite(path: String, context: RiskContext, isNewFile: Bool) -> RiskAssessment {
        let resolved = ShellCommandTokenizer.resolve(path, cwd: context.cwd, home: context.home)
        var findings = [assessPath(raw: path, resolved: resolved, context: context, writing: true)]
        if !ShellCommandTokenizer.isInside(resolved, root: context.scopeRoot) {
            findings.append(RiskAssessment(level: .high, reasons: ["Writes outside repo"]))
        }
        let name = (resolved as NSString).lastPathComponent
        if resolved.contains("/.github/workflows/") || resolved.contains("/.circleci/") {
            findings.append(RiskAssessment(level: .medium, reasons: ["Edits CI workflow"]))
        } else if RiskPatterns.sensitiveConfigNames.contains(name) || name.hasPrefix("Dockerfile") {
            findings.append(RiskAssessment(level: .medium, reasons: ["Edits \(name)"]))
        } else if resolved.contains("/.git/") {
            findings.append(RiskAssessment(level: .high, reasons: ["Edits .git internals"]))
        }
        findings.append(RiskAssessment(level: .low, reasons: [isNewFile ? "Writes \(name)" : "Edits \(name)"]))
        return RiskAssessment.combine(findings)
    }

    private func assessRead(paths: [String], context: RiskContext) -> RiskAssessment {
        var findings: [RiskAssessment] = [.low]
        for path in paths {
            let resolved = ShellCommandTokenizer.resolve(path, cwd: context.cwd, home: context.home)
            findings.append(assessPath(raw: path, resolved: resolved, context: context, writing: false))
            if !ShellCommandTokenizer.isInside(resolved, root: context.scopeRoot) {
                findings.append(RiskAssessment(level: .medium, reasons: ["Reads outside repo"]))
            }
        }
        return RiskAssessment.combine(findings)
    }

    private func assessOther(name: String, paths: [String], context: RiskContext) -> RiskAssessment {
        let lowered = name.lowercased()
        if ["multiedit", "notebookedit"].contains(lowered) {
            return RiskAssessment.combine(paths.map { assessWrite(path: $0, context: context, isNewFile: false) } + [.low])
        }
        if ["glob", "grep", "ls", "todowrite", "todoread", "exitplanmode", "taskoutput"].contains(lowered) {
            return assessRead(paths: paths, context: context)
        }
        let reason = switch lowered {
        case "webfetch": "Fetches a URL"
        case "websearch": "Web search"
        case "task", "agent": "Starts a subagent"
        default: "Runs \(name)"
        }
        return RiskAssessment.combine([RiskAssessment(level: .medium, reasons: [reason]), assessRead(paths: paths, context: context)])
    }

    private func assessMCP(name: String, argumentsJSON: String) -> RiskAssessment {
        let parts = name.components(separatedBy: "__")
        let tool = (parts.count >= 3 ? parts[2...].joined(separator: "__") : name).lowercased()
        let words = tool.split(whereSeparator: { $0 == "_" || $0 == "-" || $0 == "." }).map(String.init)
        if let verb = RiskPatterns.mcpMutatingVerbs.first(where: { verb in words.contains(verb) || words.first?.hasPrefix(verb) == true }) {
            return RiskAssessment(level: .medium, reasons: ["MCP \(verb) tool"])
        }
        if argumentsJSON.contains(".env\"") || argumentsJSON.contains("/.ssh/") || argumentsJSON.contains("/.aws/") {
            return RiskAssessment(level: .high, reasons: ["Touches secrets"])
        }
        return RiskAssessment(level: .low, reasons: ["MCP read tool"])
    }
}

/// Destructive SQL in `psql -c` / `mysql -e` / `sqlite3 db "…"` arguments.
private enum PatternsSQL {
    static func statement(_ segment: ShellSegment) -> String? {
        guard let executable = segment.executable, !["echo", "printf", "grep", "rg"].contains(executable) else { return nil }
        let text = segment.arguments.map(\.value).joined(separator: " ").uppercased()
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return ["DROP TABLE", "DROP DATABASE", "DROP SCHEMA", "TRUNCATE"].first(where: collapsed.contains)
    }

    static func isDestructive(_ segment: ShellSegment) -> Bool { statement(segment) != nil }

    static func reason(_ segment: ShellSegment) -> String { statement(segment) ?? "Destructive SQL" }
}
