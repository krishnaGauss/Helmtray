import Foundation

/// Turns a decoded blocking hook into an Inbox item: repo/branch lookup, risk, and diff.
struct ApprovalRequestFactory: Sendable {
    var classifier: RiskClassifierService = RiskClassifierService()
    var home: String = NSHomeDirectory()
    /// Reads files for diff line numbers / `Write` previews. Injected so tests stay off the disk.
    var readFile: @Sendable (String) -> String? = { DiffBuilderService.readSmallFile($0) }

    /// `nil` for non-blocking hooks.
    func make(_ hook: DecodedHook, id: UUID = UUID(), rules: RiskRuleSet, now: Date = Date()) -> ApprovalRequest? {
        var classifier = classifier
        classifier.rules = rules
        let context = hook.context
        let location = RepoLocator.locate(from: context.cwd)
        let risk = RiskContext(cwd: context.cwd, repoRoot: location?.worktreeRoot, home: home)
        let repoName = (location?.worktreeRoot ?? context.cwd).split(separator: "/").last.map(String.init) ?? "Unknown"
        let branch = location.flatMap { Self.currentBranch(worktreeRoot: $0.worktreeRoot) }

        let kind: ApprovalKind
        let toolName: String
        let payload: ApprovalPayload
        let assessment: RiskAssessment

        switch hook {
        case let .permission(_, tool):
            kind = .permission
            toolName = tool.toolName
            assessment = classifier.assess(tool, context: risk)
            payload = self.payload(for: tool, cwd: context.cwd)
        case let .skillShell(_, command, skillName):
            kind = .skillShell
            toolName = skillName.map { "Skill · \($0)" } ?? "Skill Shell"
            assessment = classifier.assessSkillShell(command: command, context: risk)
            payload = .command(command, description: skillName)
        case let .elicitation(_, request):
            kind = .elicitation
            toolName = request.serverName
            assessment = classifier.assessElicitation(request)
            payload = .elicitation(request)
        case .informational:
            return nil
        }

        return ApprovalRequest(
            id: id, kind: kind, sourceAgent: "Claude Code", sessionID: context.sessionID, cwd: context.cwd,
            repoName: repoName, branch: branch, toolName: toolName, payload: payload, risk: assessment, createdAt: now
        )
    }

    private func payload(for tool: ToolInvocation, cwd: String) -> ApprovalPayload {
        switch tool {
        case let .bash(command, description):
            return .command(command, description: description)
        case let .edit(path, old, new):
            let absolute = ShellCommandTokenizer.resolve(path, cwd: cwd, home: home)
            return .diff(DiffBuilderService.editDiff(filePath: path, oldString: old, newString: new,
                                                     fileContents: readFile(absolute)))
        case let .write(path, content):
            let absolute = ShellCommandTokenizer.resolve(path, cwd: cwd, home: home)
            return .diff(DiffBuilderService.writeDiff(filePath: path, content: content, existingContents: readFile(absolute)))
        case let .read(path):
            return .file(path: path)
        case let .mcp(_, json), let .other(_, json, _):
            return .json(json)
        }
    }

    /// Branch from `.git/HEAD` (no `git` process): `ref: refs/heads/main` → `main`, detached → short SHA.
    static func currentBranch(worktreeRoot: String) -> String? {
        let dotGit = (worktreeRoot as NSString).appendingPathComponent(".git")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit, isDirectory: &isDirectory) else { return nil }

        var gitDir = dotGit
        if !isDirectory.boolValue {
            guard let contents = try? String(contentsOfFile: dotGit, encoding: .utf8),
                  let line = contents.split(whereSeparator: \.isNewline).first, line.hasPrefix("gitdir:")
            else { return nil }
            gitDir = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
            if !gitDir.hasPrefix("/") { gitDir = (worktreeRoot as NSString).appendingPathComponent(gitDir) }
        }
        guard let head = try? String(contentsOfFile: (gitDir as NSString).appendingPathComponent("HEAD"), encoding: .utf8)
        else { return nil }
        return parseHead(head)
    }

    static func parseHead(_ contents: String) -> String? {
        let head = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        if head.hasPrefix("ref:") {
            let ref = head.dropFirst(4).trimmingCharacters(in: .whitespaces)
            return ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : ref
        }
        return head.isEmpty ? nil : String(head.prefix(7))
    }
}
