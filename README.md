<p align="center">
  <img src="docs/images/banner.jpg" alt="Helmtray: steer your AI agents and local dev stack from the macOS menu bar" width="100%">
</p>

<p align="center">
  <a href="https://github.com/krishnaGauss/Helmtray/actions/workflows/ci.yml"><img src="https://github.com/krishnaGauss/Helmtray/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/krishnaGauss/Helmtray/releases/latest"><img src="https://img.shields.io/github/v/release/krishnaGauss/Helmtray?color=0B2545" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-0B2545?logo=apple" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
  <img src="https://img.shields.io/badge/dependencies-0-2ea44f" alt="Zero dependencies">
</p>

# Helmtray

Helmtray is a native macOS menu bar app (the ship's-wheel icon) that keeps your local development
in one place:

- **Inbox:** approve or deny what Claude Code wants to run, with a risk rating, a readable reason and a diff, without leaving what you're doing.
- **Servers:** every process listening on a localhost port, grouped by project, one click to open or stop.
- **MCPs:** the MCP servers of Claude Code, Claude Desktop, Cursor and Windsurf, with a live token-cost meter for your model's context window.
- **Worktrees:** every Git worktree of your repos, with branch, dirty state and the port it's serving.

It's pure Swift with no third-party dependencies, no account and no telemetry. The only network
listener is on `127.0.0.1`.

**Install with Homebrew:**

```bash
brew install --cask krishnaGauss/tap/helmtray
```

Or download the `.dmg` from the [latest release](https://github.com/krishnaGauss/Helmtray/releases/latest). See [Install](#install) for details.

---

## Contents

1. [Install](#install)
2. [Quick start](#quick-start)
3. [Agent Inbox](#agent-inbox)
   - [Connect Claude Code](#connect-claude-code)
   - [Reading a card](#reading-a-card)
   - [Deciding](#deciding)
   - [MCP questions (elicitations)](#mcp-questions-elicitations)
   - [Notifications and floating cards](#notifications-and-floating-cards)
   - [Try it without Claude Code](#try-it-without-claude-code)
4. [Risk classifier](#risk-classifier)
5. [Servers](#servers)
6. [MCPs and the context budget](#mcps-and-the-context-budget)
7. [Worktrees](#worktrees)
8. [Keyboard shortcuts](#keyboard-shortcuts)
9. [Security and your files](#security-and-your-files)
10. [Troubleshooting](#troubleshooting)
11. [Development](#development)
12. [Compatibility](#compatibility)

---

## Install

Helmtray needs macOS 14 Sonoma or newer and runs natively on Apple Silicon and Intel.

### Homebrew

```bash
brew install --cask krishnaGauss/tap/helmtray
```

Upgrade with `brew upgrade --cask helmtray`; remove with `brew uninstall --cask helmtray` (add `--zap` to
also delete Helmtray's settings).

### Download

Grab `Helmtray-<version>.dmg` from the [latest release](https://github.com/krishnaGauss/Helmtray/releases/latest),
open it and drag **Helmtray** onto **Applications**.

Helmtray isn't notarized by Apple yet, so the first launch of a downloaded copy is blocked. Open it
once, then go to **System Settings → Privacy & Security** and click **Open Anyway** (or run
`xattr -dr com.apple.quarantine /Applications/Helmtray.app`). The Homebrew cask does this for you.

### Build from source

You need Swift 6, which comes with Xcode or the Command Line Tools:

```bash
xcode-select --install
```

Clone the repo and build the app:

```bash
git clone https://github.com/krishnaGauss/Helmtray.git
cd Helmtray
scripts/bundle-app.sh release
open build/Helmtray.app
```

`bundle-app.sh` builds Helmtray and wraps it in `build/Helmtray.app` with its icon. It has no Dock
icon, and macOS notifications work because it's a real `.app`. You can drag it into
`/Applications` and add it under **System Settings → General → Login Items** to start it at login.

> **Quick dev loop:** `swift run Helmtray` also works. Running outside a `.app` bundle, Helmtray
> can't use macOS notifications, so approvals appear as [floating cards](#notifications-and-floating-cards) instead.

## Quick start

<img src="docs/images/menu-bar.png" alt="Helmtray in the menu bar with an amber badge showing 4 pending approvals" width="290">

1. **Click the ship's wheel** in the menu bar. The amber number is how many agent requests are waiting.
2. **Open the Inbox tab** (⌘1) and click **Install Claude Code Hooks**.
3. **Start a new `claude` session.** From now on its permission prompts also show up in Helmtray.
4. **Switch tabs** with ⌘1–⌘4 and **search** any tab with ⌘K.
5. **Pick a project** from the menu at the top left to scope every tab to one repo.

---

## Agent Inbox

<p align="center"><img src="docs/images/inbox.png" alt="The Inbox: a low-risk edit with an inline diff above a high-risk force push" width="430"></p>

When Claude Code needs permission to run something, it asks Helmtray at the same time as it asks in
the terminal. Helmtray shows the request, works out how risky it is, and sends your answer back. If
you don't answer, Claude Code simply keeps waiting in the terminal as usual.

### Connect Claude Code

<p align="center"><img src="docs/images/inbox-setup.png" alt="Empty Inbox with the hook setup card and the Simulate Approval menu" width="430"></p>

Click **Install Claude Code Hooks** in the empty Inbox, or use the gear menu → **Install Claude Code
Hooks**. Helmtray adds HTTP hooks to `~/.claude/settings.json` for these events:

| Event | What Helmtray does |
|---|---|
| `PermissionRequest` | Shows a card and waits for Allow / Deny (up to 4 minutes). |
| `PreSkillShellCommand` | Shows a High Risk card for a shell command an MCP skill wants to run. |
| `Elicitation` | Shows the MCP server's question as a form, or a link to open. |
| `Notification`, `Stop` | Tells you when Claude needs attention or has finished. Answered instantly. |
| `SessionEnd` | Clears that session's leftover cards. Answered instantly. |

Each entry looks like this. Your token is generated on first launch, and Helmtray never touches
other hooks or settings:

```json
{
  "hooks": {
    "PermissionRequest": [
      {
        "hooks": [
          {
            "type": "http",
            "url": "http://127.0.0.1:47821/v1/hook",
            "timeout": 240,
            "headers": { "X-Helmtray-Token": "<64-character token>" }
          }
        ]
      }
    ]
  }
}
```

- Hooks load when a Claude Code session starts, so **start a new session** after installing.
- If Helmtray has to move to another port because 47821 was taken, it updates its installed hooks by itself. If they still don't match, the card and the gear menu offer **Update Hooks**.
- **Uninstall Claude Code Hooks** in the gear menu removes Helmtray's entries and nothing else.

### Reading a card

<p align="center"><img src="docs/images/card-high-risk.png" alt="A High Risk card for a force push" width="430"></p>

Each card shows, from top to bottom:

- **Header:** the agent, the tool (`Bash`, `Edit`, `mcp__github__create_issue`…), the risk pill and how long it has been waiting.
- **Reason strip:** why it got that rating, for example `Force push · Bash` or `Touches .env.production · Bash`.
- **Body:** the exact command, a red/green diff for `Edit` and `Write`, the file for `Read`, or the arguments of an MCP tool.
- **Actions:** **Terminal** (answer in Claude Code instead), a reason button, **Deny** and **Allow**.

Cards are grouped by **repo · branch**, so parallel sessions in different worktrees stay apart. Press
Space or click the chevron to expand a card to its full command, diff and working directory.

### Deciding

| You do | Claude Code gets |
|---|---|
| **Allow** (click, or ⌘⏎) | The tool runs. |
| **Deny** (click, or ⌘⌫) | The tool is blocked. Claude sees your reason, or "Denied in Helmtray". |
| Type a reason, then ⌘⌫ | The tool is blocked and Claude sees your text, e.g. "use `make clean` instead". |
| **Terminal** | Nothing from Helmtray. Answer in Claude Code's own prompt. |
| Nothing for ~4 minutes | Nothing from Helmtray. The prompt stays in the terminal. |
| Quit Helmtray | Every waiting request is handed back to the terminal first. |

**High Risk is harder to allow by accident.** On a red card, Deny is the highlighted button and Allow
is muted. ⌘⏎ has to be pressed twice within 4 seconds, while clicking **Allow** works right away.

Open **Recent Decisions** at the bottom of the Inbox to see your last 10 answers with time, repo,
risk and verdict.

### MCP questions (elicitations)

MCP servers can ask you for input mid-task. Helmtray shows two kinds:

<table>
<tr>
<td width="50%"><img src="docs/images/card-elicitation-form.png" alt="An elicitation form with a picker, a switch and a number field"></td>
<td width="50%"><img src="docs/images/card-elicitation-url.png" alt="A URL elicitation with the linear.app domain highlighted"></td>
</tr>
<tr>
<td><b>Form:</b> fields are built from the server's schema (text, numbers, switches, pick-lists) and checked before anything is sent.</td>
<td><b>Link:</b> the domain is highlighted so look-alikes stand out. Helmtray never loads the link itself; it opens only when you click.</td>
</tr>
</table>

**Accept**, **Decline** and **Cancel** are separate answers. Decline tells the server "no", while
Cancel just dismisses the question, and the server may ask again.

### Notifications and floating cards

<p align="center"><img src="docs/images/floating-cards.png" alt="Two floating quick-approve cards: an edit with a diff and a high-risk force push" width="400"></p>

Requests also reach you outside the popover:

- **Floating Quick-Approve Cards** (on by default) appear in the top-right corner of the screen. Up to 3 stack at once. They show the diff or command and can be answered in place. They never take focus from your editor, and a High Risk card also plays the *Basso* sound.
- **macOS notifications** with **Allow / Deny / Inspect** buttons are used instead when you turn floating cards off in the gear menu. Clicking Allow or Deny on the banner answers Claude Code immediately. This needs the `.app` from `scripts/bundle-app.sh`.

**Inspect** opens Helmtray on that request. When Claude finishes or stops with an error, you get a
short notice too.

### Try it without Claude Code

**Simulate Approval ▾** in the Inbox adds a fake request of every kind: *Edit Diff*, *Safe Test
Bash*, *High-Risk .env Read*, *Force Push*, *MCP Skill Shell*, *MCP Elicitation Form* and *MCP
Elicitation URL*. Use it to see the cards, shortcuts and notifications in a couple of seconds.
Simulated cards are marked **SIM** and never reach an agent.

---

## Risk classifier

Every request is rated in well under a millisecond, without any AI model and without running
anything.

| Rating | Colour | Examples |
|---|---|---|
| **High Risk** | Red | Reading or writing secrets (`.env*`, `*.pem`, `*.key`, `id_rsa`, `~/.ssh`, `~/.aws`, `~/.kube`, Keychain, `printenv`) · `rm -rf` · `git push --force` · `git reset --hard` · `git clean -f` · `DROP TABLE` · `terraform destroy` · `kubectl delete` · `curl … \| sh` · `base64 -d \| bash` · `eval` · uploading files with `curl -d @file` · `nc` · `sudo` · `chmod 777` · `osascript` · `launchctl` · writing outside the repo · editing `~/.zshrc` or `~/.claude/settings.json` · `python -c` / `node -e` code that touches secrets or the network · any MCP skill shell command |
| **Review** | Amber | Commands with side effects (`npm install`, `brew`, `git commit`, `docker`, `curl`) · harmless `python -c` · edits to `package.json`, `Dockerfile`, `Makefile`, `.github/workflows/*` · MCP tools that create, update, delete, send or run · MCP questions |
| **Low Risk** | Blue | Editing source files inside the repo · read-only and test commands: `ls`, `cat`, `rg`, `git status`, `git diff`, `git log`, `swift test`, `pytest`, `npm test`… |

**It reads commands the way a shell does.** Quoted text is not a command, so `echo "don't run rm
-rf"` stays low. Chained commands are each checked, so `echo ok && rm -f -r build` is caught.
Commands hidden in `$(…)`, backticks or `bash -c "…"` are checked too, so `echo $(cat
.env.production)` is caught. Paths like `../../.env` or `~/.ssh/id_rsa` are resolved before they
are checked.

### Your own rules

Gear menu → **Open risk-rules.json** creates and opens
`~/Library/Application Support/Helmtray/risk-rules.json`:

```json
{
  "safeCommandPrefixes": ["rm -rf dist", "rm -rf .next", "rm -rf node_modules"],
  "extraHighRiskPaths": ["migrations/", "prod.config"]
}
```

- **`safeCommandPrefixes`:** commands that start with these words drop from High Risk to Review. Secret, protected-path and outside-repo checks still apply, so `rm -rf dist .env` stays red.
- **`extraHighRiskPaths`:** any file path containing one of these is always High Risk ("Custom protected path").

Changes apply to the next request; there's no need to restart.

---

## Servers

<p align="center"><img src="docs/images/servers.png" alt="Servers tab: dev servers grouped by project, with ports and memory" width="430"></p>

- Finds every process listening on a local port and names its framework: Next.js, Vite, Astro, FastAPI, Postgres, Redis and more.
- Groups them by Git project; everything else goes under **Other Ports**.
- Hover a row to **open it in the browser**, **copy the address** or **stop** it. Stopping asks politely first and forces only if the process ignores it.
- **Stop All** in the footer stops every server inside a Git project, or only the selected project's. Click twice to confirm.

## MCPs and the context budget

<p align="center"><img src="docs/images/mcps.png" alt="MCPs tab with the context budget card over the limit" width="430"></p>

- Lists the MCP servers of every AI tool Helmtray finds, plus the selected project's `.mcp.json`. Click a tool's badge to show only its servers.
- Turn servers on or off with their switch, or group them into **clusters** (click **+**, then right-click a server to add it) and switch a whole group at once.
- **Context budget:** Helmtray asks each server for its tool list and estimates how many tokens those tool descriptions take up in every conversation:
  - Pick your model from the pill. Local models loaded in Ollama, LM Studio or llama.cpp are detected automatically.
  - The bar turns amber, then red, when tool descriptions take more than 10% of the context window (at most 25K tokens) or there are more than 40 tools.
  - **Trim Unused** switches off the heaviest servers until you're back under the limit. **Undo Trim** brings them back.

## Worktrees

<p align="center"><img src="docs/images/worktrees.png" alt="Worktrees tab: branches with dirty markers and linked ports" width="430"></p>

- Lists every worktree of your repos. Repos with a running server appear automatically; add others with **Add Repository…**.
- Shows the branch, the number of uncommitted files (orange dot) and the port of any server running there.
- Hover to open a worktree in **Terminal** or **Finder**, or to **remove** it. Removing asks first if there are uncommitted changes, never forces without your OK, and always keeps the branch.

---

## Keyboard shortcuts

| Keys | Where | Action |
|---|---|---|
| ⌘1 / ⌘2 / ⌘3 / ⌘4 | Popover | Inbox / Servers / MCPs / Worktrees |
| ⌘K, then Esc | Popover | Search the current tab, then close search |
| ↑ / ↓ | Inbox | Select the previous / next request |
| Space | Inbox | Expand or collapse the selected card |
| ⌘⏎ | Inbox | Allow the selected request (press twice for High Risk) |
| ⌘⌫ | Inbox | Deny the selected request (with the typed reason, if any) |
| ⌘⏎ | Floating card | Allow (normal cards) or Deny (High Risk cards) |
| ⌘Q | Gear menu | Quit |

---

## Security and your files

**The hook bridge**
- Listens on `127.0.0.1` only, on port 47821, or the next free one up to 47830.
- Every request must carry your random 64-character token, otherwise the answer is `401`. The token is stored with owner-only permissions (`0600`).
- Helmtray never fetches URLs from MCP servers and never runs the commands it rates.

**Files Helmtray writes**

| File | What | Safety |
|---|---|---|
| `~/.claude/settings.json` | Helmtray's hook entries (only when you click Install) | Backup `settings.json.helmtray.bak` before the first change. Other keys and hooks are untouched, writes are atomic, and an unreadable file is never overwritten. |
| MCP configs of your AI tools | The `mcpServers` section (only when you flip a switch) | Same rules: `<file>.helmtray.bak` backup, original permissions kept. |
| `~/Library/Application Support/Helmtray/` | `bridge-token`, `vault.json` (switched-off servers, clusters, token measurements), `risk-rules.json` | Owner-only permissions. |

---

## Troubleshooting

| Problem | Fix |
|---|---|
| Nothing appears in the Inbox | Check that the Inbox card says **Installed**, then start a *new* `claude` session. |
| The card says **Update Hooks** | The hooks point at an old port or token. Click **Update Hooks**, then start a new session. |
| "Bridge offline" | Ports 47821–47830 are all busy. Check with `lsof -iTCP:47821-47830 -sTCP:LISTEN` and quit whatever holds them. |
| No macOS notifications | Use the `.app` from `scripts/bundle-app.sh`, allow notifications in System Settings → Notifications → Helmtray, and turn off *Floating Quick-Approve Cards*. |
| Is the bridge running? | `curl http://127.0.0.1:47821/v1/health` should print `{"status":"ok"}`. |
| Remove everything | Gear menu → **Uninstall Claude Code Hooks**, quit Helmtray, delete `~/Library/Application Support/Helmtray`. |

---

## Development

```bash
swift build                 # debug build
swift run Helmtray          # run without a bundle (floating cards instead of notifications)
swift test                  # all tests (Swift Testing)
scripts/bundle-app.sh       # build/Helmtray.app; `release dist` for an optimised dist/Helmtray.app
scripts/make-dmg.sh 0.2.0   # universal (arm64 + x86_64) dist/Helmtray-0.2.0.dmg plus its .sha256
scripts/render-assets.sh    # re-render the README images, banner and app icon from the real views
```

- **CI** (`.github/workflows/ci.yml`) runs on pull requests and on `main`:
  - It builds with warnings as errors.
  - It runs the core tests and the Agent Inbox tests as separate steps.
  - It bundles and verifies `Helmtray.app`, then uploads it as an artifact.
- **Releases** (`.github/workflows/release.yml`): push a tag such as `v0.2.0` and it runs the tests,
  builds the universal `.dmg`, publishes a GitHub release and bumps the cask in
  [krishnaGauss/homebrew-tap](https://github.com/krishnaGauss/homebrew-tap). The cask bump needs a
  `HOMEBREW_TAP_TOKEN` secret (fine-grained token, Contents read & write on the tap). The cask's
  source is `packaging/homebrew/helmtray.rb`.
- **Tests** use Swift Testing and never touch your real configs. They cover:
  - the shell tokenizer and risk classifier, including every example above
  - the exact hook JSON in and out
  - a real localhost HTTP bridge: token check, concurrent held requests, instant `SessionEnd`, timeouts and flush on quit
  - lossless install and uninstall of `settings.json`
- **Screenshots** in this README are rendered from the app's own SwiftUI views with made-up demo data (`Tests/HelmtrayTests/ReadmeAssets`), so they always match the code.

```
Sources/Helmtray/
├── App/          entry point, app state, polling
├── Models/       approvals, risk, diffs, elicitation schemas, servers, MCPs, worktrees
├── Services/     hook bridge, hook codec/installer, tokenizer, risk classifier, notifications,
│                 port scanner, MCP config + token probes, git worktrees
├── ViewModels/   Inbox, Servers, MCPs, Worktrees
└── Views/        popover, tabs, Inbox cards, diff view, floating panel
```

See [PLAN.md](PLAN.md) for the build log of each phase.

## Compatibility

| | |
|---|---|
| macOS | 14 Sonoma or newer |
| Mac | Apple Silicon (tested) and Intel (should work, not tested yet) |
| Swift | 6.0 or newer |
| Dependencies | None: Foundation, SwiftUI, AppKit, Network and UserNotifications only |
| Agents | Claude Code (HTTP hooks) |

| AI tool | MCP config file |
|---|---|
| Claude Desktop | `~/Library/Application Support/Claude/claude_desktop_config.json` |
| Claude Code | `~/.claude.json` |
| Cursor | `~/.cursor/mcp.json` |
| Windsurf | `~/.codeium/windsurf/mcp_config.json` |
| Any project | `<repo>/.mcp.json` (when that project is selected) |
