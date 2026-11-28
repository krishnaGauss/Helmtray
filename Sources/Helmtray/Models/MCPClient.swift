import Foundation

/// An AI client whose MCP server list Helmtray can read and edit.
enum MCPClient: Hashable, Sendable, Identifiable {
    case claudeDesktop
    case claudeCode
    case cursor
    case windsurf
    /// A project-scoped `.mcp.json` at the repository root.
    case project(rootPath: String)

    /// User-level clients, in display order.
    static let globalClients: [MCPClient] = [.claudeDesktop, .claudeCode, .cursor, .windsurf]

    /// Top-level key holding the server dictionary in every supported file.
    static let serversKey = "mcpServers"

    /// Stable identifier used for vault keys and cluster membership.
    var id: String {
        switch self {
        case .claudeDesktop: "claude-desktop"
        case .claudeCode: "claude-code"
        case .cursor: "cursor"
        case .windsurf: "windsurf"
        case let .project(root): "project:\(root)"
        }
    }

    var displayName: String {
        switch self {
        case .claudeDesktop: "Claude Desktop"
        case .claudeCode: "Claude Code"
        case .cursor: "Cursor"
        case .windsurf: "Windsurf"
        case let .project(root): "\(URL(fileURLWithPath: root).lastPathComponent) (.mcp.json)"
        }
    }

    var systemImage: String {
        switch self {
        case .claudeDesktop: "macwindow"
        case .claudeCode: "terminal"
        case .cursor: "cursorarrow.rays"
        case .windsurf: "wind"
        case .project: "folder"
        }
    }

    /// What the user must do for an edit to take effect.
    var applyHint: String {
        switch self {
        case .claudeDesktop: "Restart Claude Desktop to apply"
        case .claudeCode: "Applies to new Claude Code sessions"
        case .cursor: "Cursor reloads MCPs automatically"
        case .windsurf: "Refresh MCPs in Windsurf to apply"
        case .project: "Applies to new sessions in this project"
        }
    }

    func configURL(home: URL) -> URL {
        switch self {
        case .claudeDesktop:
            home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
        case .claudeCode:
            home.appendingPathComponent(".claude.json")
        case .cursor:
            home.appendingPathComponent(".cursor/mcp.json")
        case .windsurf:
            home.appendingPathComponent(".codeium/windsurf/mcp_config.json")
        case let .project(root):
            URL(fileURLWithPath: root).appendingPathComponent(".mcp.json")
        }
    }
}
