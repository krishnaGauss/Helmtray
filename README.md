# Helmtray

A small macOS menu bar app for local development.

## What it is

Helmtray lives in your menu bar (the ship's-wheel icon) and gives you one place to see and control:

- **Dev servers**: everything listening on a localhost port.
- **MCP servers**: the MCP configs of your AI tools (Claude, Cursor, Windsurf).
- **Git worktrees**: every worktree of your repos.

It's a native Swift app with no third-party dependencies, no account and no setup.

## How to set it up

You need Swift 6 or newer. Installing Xcode or the Command Line Tools gets you that:

```bash
xcode-select --install
```

Then download Helmtray and run it:

```bash
git clone https://github.com/krishnaGauss/Helmtray.git
cd Helmtray
swift run Helmtray
```

The icon appears in your menu bar. There's no Dock icon or main window.

To build an optimised version instead:

```bash
swift build -c release
.build/release/Helmtray
```

To run the tests:

```bash
swift test
```

> Helmtray runs as a plain executable for now, not as a `.app`. That means it won't start at login on its own yet.

## Compatibility

| | |
|---|---|
| macOS | 14 Sonoma or newer |
| Mac | Apple Silicon (tested) and Intel (should work, not tested yet) |
| Swift | 6.0 or newer |
| Dependencies | None. It only uses Apple's own frameworks. |

Supported AI tools for MCP configs:

| Tool | Config file |
|---|---|
| Claude Desktop | `~/Library/Application Support/Claude/claude_desktop_config.json` |
| Claude Code | `~/.claude.json` |
| Cursor | `~/.cursor/mcp.json` |
| Windsurf | `~/.codeium/windsurf/mcp_config.json` |
| Any project | `<repo>/.mcp.json` (when that project is selected) |

## What it does

### Servers tab
- Finds every process listening on a local port.
- Labels it with its framework, for example Next.js, Vite, FastAPI, Postgres or Redis.
- Shows each one's memory use and port.
- Groups servers by Git project. Anything outside a repo goes under **Other Ports**.
- Stops a server gently first, then forces it only if it doesn't respond.

### MCPs tab
- Lists the MCP servers configured in each AI tool.
- Turns any server on or off with a switch.
- Lets you group servers into **clusters** and turn a whole cluster on or off at once.

Your config files are handled carefully:

- Only the `mcpServers` section is changed. Every other setting stays as it was.
- Before the first change to a file, a backup is saved next to it as `<file>.helmtray.bak`.
- A server you turn off is stored in `~/Library/Application Support/Helmtray/vault.json`. Turning it back on restores it exactly.
- Files are saved in one safe step, and they keep their original permissions.
- A file Helmtray can't read properly is never overwritten.

### Worktrees tab
- Lists the worktrees of your repos. Repos with a running server show up automatically, and you can add others.
- Shows each worktree's branch and whether it has uncommitted changes. If a dev server is running there, its port is shown too.
- Opens a worktree in Terminal or Finder.
- Removes worktrees safely:
  - It asks for confirmation if there are uncommitted changes.
  - It never forces a removal without your OK.
  - Your branch is always kept.

### In the background
- Checks every 3 seconds while the menu is open, and every 15 seconds while it's closed, so it uses almost no CPU.
- Refreshes immediately whenever you open the menu.

## How to use

1. **Open it** by clicking the ship's-wheel icon in the menu bar.
2. **Switch tabs** with the Servers, MCPs and Worktrees buttons, or with ⌘1, ⌘2 and ⌘3.
3. **Search** with ⌘K, then type to filter the current tab. Press Esc to close the search.
4. **Pick a project** from the menu at the top left. All three tabs then show only that project. Choose **Add Repository…** to add a repo that isn't listed.
5. **Hover over a row** to see its actions:
   - **Servers:** open in browser, copy address, or stop.
   - **Worktrees:** open in Terminal, show in Finder, or remove.
6. **Stop everything** with **Stop All** at the bottom, then click again to confirm. It only stops servers inside Git projects (or inside the selected project).
7. **Turn an MCP server on or off** with its switch, then restart or reload that tool. The banner tells you what to do.
8. **Make a cluster** by clicking **+** next to Clusters and typing a name. Then right-click any MCP server to add it.
9. **Quit** from the gear menu at the top right.

### Shortcuts

| Keys | Action |
|---|---|
| ⌘1 / ⌘2 / ⌘3 | Servers / MCPs / Worktrees |
| ⌘K | Open or close search |
| Esc | Close search |
| ⌘Q | Quit (from the gear menu) |
