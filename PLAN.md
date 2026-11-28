# Helmtray — MVP Build Plan

Native macOS 14+ menu bar control plane for local dev: localhost servers/ports, MCP server
configs across AI clients, and Git worktrees. Swift 6 (strict concurrency), SwiftUI + minimal
AppKit, zero third-party dependencies, SwiftPM executable target `Helmtray`.

**Toolchain notes**
- Built with Swift 6.1 / Command Line Tools. XCTest is *not* shipped with CLT, so all tests use
  **Swift Testing** (`import Testing`, `@Test`, `#expect`).
- Tests use `@testable import Helmtray` against the executable target (supported by SwiftPM on macOS).

**Checkpoint rule (every phase)**
1. `swift build` and `swift test` pass with zero errors and zero warnings.
2. Tick the checkboxes below.
3. Stop, summarize, wait for confirmation before the next phase.

---

## Step 0 — Plan
- [x] Write `PLAN.md` with phases, files, and verification checks

## Phase 1 — Shell
Files
- [x] `Package.swift` (tools 6.0, `.macOS(.v14)`, executable `Helmtray`, test target `HelmtrayTests`)
- [x] Directory scaffold: `App/`, `Models/`, `Services/`, `ViewModels/`, `Views/{Components,Servers,MCPs,Worktrees}`
- [x] `App/HelmtrayApp.swift` — `@main`, `MenuBarExtra(.window)` with `helm` symbol, `.accessory` activation policy
- [x] `App/AppState.swift` — `@Observable @MainActor` coordinator (selected tab, search state, tab counts)
- [x] `Models/AppTab.swift` — `servers | mcps | worktrees` with title + SF Symbol
- [x] `Views/PopoverRootView.swift` — 360pt wide, ≤520pt tall, `.ultraThinMaterial`, header / tabs / content / footer
- [x] `Views/Components/HeaderBarView.swift` — project pill (placeholder menu), search toggle + inline field, settings menu (Quit)
- [x] `Views/Components/TabBarView.swift` — segmented `Servers (N) | MCPs (N) | Worktrees (N)`
- [x] `Views/Components/FooterBarView.swift` — summary readout + disabled "Stop All"
- [x] `Views/Components/EmptyStateView.swift` — per-tab placeholder (replaced in Phases 2–4)
- [x] `Tests/HelmtrayTests/AppShellTests.swift` — smoke tests for `AppTab` / `AppState`

Verification
- [x] `swift build` — 0 errors, 0 warnings
- [x] `swift test` — all pass
- [x] Launch check: binary runs and registers as `UIElement` (accessory — no Dock icon)
- [ ] Manual (user): helm icon in menu bar; popover shows header, 3 tabs, footer; Quit works

## Phase 2 — Servers
Files
- [x] `Models/DevServer.swift` — port, pid, command, framework label, RSS bytes, cwd, repo root
- [x] `Models/ProjectContext.swift` — repo name, root path, servers (worktrees field added in Phase 4)
- [x] `Services/ShellRunner.swift` — async `Process` wrapper: timeout, stdout/stderr capture, exit code, `Sendable`
- [x] `Services/PortScannerService.swift` — `PortScanning` protocol + impl: `lsof -iTCP -sTCP:LISTEN -nP -F pcn`,
      `ps -o rss=,command= -p`, `lsof -a -p <pid> -d cwd -Fn`, `.git` walk-up, framework mapping (pure parsers)
- [x] `Services/ProcessControlService.swift` — SIGTERM → wait → SIGKILL fallback, Stop All
- [x] `ViewModels/ServersViewModel.swift` — project grouping, "Other Ports", filtering, stop actions
- [x] `Views/Servers/ServersTabView.swift` — grouped sections + collapsible "Other Ports"
- [x] `Views/Servers/ServerRowView.swift` — 44pt row, green dot, framework, mono `:port` pill, RAM, Open/Copy/Stop
- [x] `App/AppState.swift` — wire scanner + initial scan on launch; footer summary + Stop All live
- [x] `Services/Parsers/` — `LsofParser`, `PsParser`, `FrameworkDetector`, `RepoLocator` (pure, unit-tested)
- [x] `Services/SystemActions.swift` — NSWorkspace/NSPasteboard seam for testable view models
- [x] `Views/Components/PortPillView.swift` — shared mono `:port` capsule
- [x] Tests: `LsofParserTests` (+ps), `FrameworkDetectorTests`, `RepoLocatorTests`, `PortScannerServiceTests`,
      `ProcessTests` (ShellRunner + ProcessControl), `ServersViewModelTests`, `LiveScanTests`

Verification
- [x] `swift build` / `swift test` clean
- [x] Parsers tested against captured `lsof -F` fixtures (IPv4/IPv6, duplicate PIDs, `*:port`, multiple ports per PID)
- [x] Framework mapping covers next, vite, uvicorn/fastapi, postgres, redis-server, node, python + unknown fallback
- [x] Live test (`LiveScanTests`): real `python3 -m http.server` in a temp Git repo is detected, grouped, stopped
- [ ] Manual (user): Servers tab shows live rows; hover → Open / Copy / Stop; Stop All asks for a second click

## Phase 3 — MCPs
Files
- [x] `Models/MCPClient.swift` — Claude Desktop, Claude Code (user), Cursor, Windsurf, project `.mcp.json`; config paths
- [x] `Models/MCPServerEntry.swift` — name, command/url, transport (stdio/http), raw JSON, enabled, client
- [x] `Models/MCPCluster.swift` — named group of server IDs
- [x] `Services/MCPConfigService.swift` — protocol + impl: `JSONSerialization` `[String: Any]`, mutate only `mcpServers`,
      `.prettyPrinted + .sortedKeys` (+ `.withoutEscapingSlashes`), one `<file>.helmtray.bak` per file per session,
      vault-first disable, retry on concurrent modification
- [x] `Services/JSONConfigFile.swift` — safe IO: symlink resolution, unchanged-since-read check, backup,
      atomic temp-file + `rename(2)` that keeps the original POSIX mode (no 0644 window for 0600 secrets)
- [x] `Services/MCPVaultStore.swift` — `~/Library/Application Support/Helmtray/vault.json` (disabled defs + clusters)
- [x] `ViewModels/MCPViewModel.swift` — client detection, server/cluster toggles, sync feedback banner
- [x] `Views/MCPs/MCPsTabView.swift` — client badges, Clusters, Individual MCPs
- [x] `Views/MCPs/MCPRowView.swift` — name, transport badge, toggle
- [x] `Tests/HelmtrayTests/MCPConfigServiceTests.swift`, `MCPVaultStoreTests.swift` (temp dirs only, never real configs)

Verification
- [x] `swift build` / `swift test` clean
- [x] Test: unrelated top-level keys survive disable → enable round trip byte-for-byte semantically
- [x] Test: `.helmtray.bak` created on first write only, matches original contents
- [x] Test: disabled server's full JSON object restored losslessly from vault
- [x] Tests: permissions preserved (0600), symlinks survive, invalid JSON / bad `mcpServers` never written,
      concurrent-modification refusal, corrupt vault never overwritten, native `"disabled": true` handling
- [ ] Manual (user): toggle a real MCP off/on; diff config against `.bak`

## Phase 4 — Worktrees
Files
- [x] `Models/GitWorktree.swift` — path, branch, HEAD, isDirty, isMain, linked port
- [x] `Services/GitWorktreeService.swift` — protocol + impl: `git -C <repo> worktree list --porcelain`,
      `git -C <wt> status --porcelain`, `git worktree remove <path>` (never `--force` without explicit confirm)
- [x] `ViewModels/WorktreesViewModel.swift` — listing, link to DevServer cwd, open Terminal/Finder, guarded prune
- [x] `Views/Worktrees/WorktreesTabView.swift`
- [x] `Views/Worktrees/WorktreeRowView.swift` — branch, dirty dot, `:port` pill, Terminal/Finder/Prune
- [x] `Services/Parsers/WorktreePorcelainParser.swift` — pure parser; `Services/Parsers/Paths.swift` — `realpath`
      canonical paths (Foundation's URL resolving strips `/private`, breaking lsof ↔ git matching)
- [x] `Services/SystemActions.swift` — + Reveal in Finder, Open in Terminal, NSAlert confirm (Cancel is default), folder picker
- [x] `ViewModels/BannerState.swift` — shared auto-dismissing banner (MCP + Worktrees)
- [x] Repo sources: repos of running servers (sticky for the session) + user-pinned repos ("Add Repository…", UserDefaults)
- [x] `Models/ProjectContext.swift` — `worktrees` field
- [x] Tests: `WorktreePorcelainParserTests`, `GitWorktreeServiceTests`, `WorktreesViewModelTests`, `LiveGitWorktreeTests`

Verification
- [x] `swift build` / `swift test` clean
- [x] Parser tests: main + linked worktrees, detached HEAD, bare, locked, prunable entries
- [x] Service never adds `--force` unless asked; background reads use `--no-optional-locks`
- [x] VM: clean → no alert/no force; dirty/unknown → alert, `--force` only on confirm; server-backed → alert; main/locked refused
- [x] Live test: real git repo — dirty detection, git refuses dirty removal without force, branches kept, prune stale
- [ ] Manual (user): Worktrees tab lists repos; hover → Terminal / Finder / Prune; dirty Prune shows an alert

## Phase 5 — Integration & Polish
Files / work
- [x] Active project switching via header pill (`ProjectContext.catalog`), scoping all three tabs, counts, footer
      and Stop All, plus the project's `.mcp.json` (listed first); selection persisted, dropped if the folder is gone
- [x] "Add Repository…" in the pill menu pins and selects a repo
- [x] `⌘K` search toggle + instant filtering across the active tab (Esc closes)
- [x] `⌘1` / `⌘2` / `⌘3` tab shortcuts (`KeyboardShortcutsView`)
- [x] Hover-only row actions with smooth transitions (Servers, Worktrees; MCP rows keep their switch visible)
- [x] Smart polling (`PollingPolicy`): 3s while the popover is on screen, 15s when closed; opening triggers an
      immediate full refresh; visibility from window occlusion/key notifications (`WindowVisibilityReader`)
- [x] Zero-setup first launch: polling starts in `HelmtrayApp.init`, tick 0 scans ports + MCPs + worktrees

Verification
- [x] `swift build` / `swift test` clean (99 tests)
- [x] Tests for filtering + project scoping (`AppStateTests`): catalog, scoped counts/sections/Stop All,
      search within a project, persistence/restore, visibility-driven intervals, polling cadence
- [ ] Manual (user): shortcuts work while popover is key; search filters rows live
- [ ] Manual (user): Activity Monitor shows ~0% CPU with popover closed
