import Foundation

/// What a blocking hook asks for.
enum ApprovalKind: String, Equatable, Sendable {
    /// `PermissionRequest`: Claude Code wants to run a tool.
    case permission
    /// `PreSkillShellCommand`: an MCP skill wants to run a shell command.
    case skillShell
    /// `Elicitation`: an MCP server asks the user for input.
    case elicitation
}

/// A tool call decoded from a hook's `tool_name` + `tool_input`.
enum ToolInvocation: Equatable, Sendable {
    case bash(command: String, description: String?)
    case edit(filePath: String, oldString: String, newString: String)
    case write(filePath: String, content: String)
    case read(filePath: String)
    /// `mcp__<server>__<tool>` with its arguments as pretty JSON.
    case mcp(name: String, argumentsJSON: String)
    /// Anything else; `paths` are any `file_path` / `path` / `notebook_path` arguments.
    case other(name: String, argumentsJSON: String, paths: [String])

    var toolName: String {
        switch self {
        case .bash: "Bash"
        case .edit: "Edit"
        case .write: "Write"
        case .read: "Read"
        case let .mcp(name, _): name
        case let .other(name, _, _): name
        }
    }
}

/// What a card's body renders.
enum ApprovalPayload: Equatable, Sendable {
    case command(String, description: String?)
    case diff(DiffPreview)
    case file(path: String)
    case json(String)
    case elicitation(ElicitationRequest)
}

/// How a request ended (or that it hasn't yet).
enum ApprovalStatus: Equatable, Sendable {
    case pending
    case allowed
    case denied(reason: String?)
    /// Handed back to Claude Code's own terminal prompt (`{}`).
    case deferred
    /// Timed out, or the session ended / the client hung up.
    case expired
    case accepted
    case declined
    case cancelled

    var isPending: Bool { self == .pending }

    var verdict: String {
        switch self {
        case .pending: "Pending"
        case .allowed: "Allowed"
        case .denied: "Denied"
        case .deferred: "Terminal"
        case .expired: "Expired"
        case .accepted: "Accepted"
        case .declined: "Declined"
        case .cancelled: "Cancelled"
        }
    }
}

/// A pending (or resolved) item in the Inbox.
struct ApprovalRequest: Identifiable, Equatable, Sendable {
    let id: UUID
    let kind: ApprovalKind
    /// The agent that asked, e.g. `Claude Code`.
    let sourceAgent: String
    let sessionID: String
    let cwd: String
    let repoName: String
    let branch: String?
    let toolName: String
    let payload: ApprovalPayload
    let risk: RiskAssessment
    let createdAt: Date
    var status: ApprovalStatus = .pending
    var resolvedAt: Date?
    /// Created by "Simulate Approval": resolves locally, no HTTP hook is waiting.
    var isSimulated = false

    /// `repo · branch` grouping key.
    var projectLabel: String {
        guard let branch, !branch.isEmpty else { return repoName }
        return "\(repoName) · \(branch)"
    }

    /// Short single-line description for history rows and notification bodies.
    var headline: String {
        switch payload {
        case let .command(command, _): command.split(whereSeparator: \.isNewline).first.map(String.init) ?? command
        case let .diff(diff): "\(toolName) \(diff.fileName)  \(diff.statsLabel)"
        case let .file(path): "\(toolName) \((path as NSString).lastPathComponent)"
        case .json: toolName
        case let .elicitation(request): "\(request.serverName): \(request.message)"
        }
    }

    /// Seconds waited so far (or until resolution), floored.
    func waitedSeconds(now: Date = Date()) -> Int {
        max(0, Int((resolvedAt ?? now).timeIntervalSince(createdAt)))
    }

    /// `0:07`, `2:41`
    static func formatWait(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// How the user (or a timeout) answered a blocking hook.
enum HookDecision: Equatable, Sendable {
    case allow
    case deny(reason: String?)
    /// Reply `{}` so Claude Code falls back to its terminal prompt.
    case deferToTerminal
    case elicitationAccept(content: [String: ElicitationValue])
    case elicitationDecline
    case elicitationCancel

    var resultingStatus: ApprovalStatus {
        switch self {
        case .allow: .allowed
        case let .deny(reason): .denied(reason: reason)
        case .deferToTerminal: .deferred
        case .elicitationAccept: .accepted
        case .elicitationDecline: .declined
        case .elicitationCancel: .cancelled
        }
    }
}
