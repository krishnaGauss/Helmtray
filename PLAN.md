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

## Phase 6 — Live MCP Token-Cost Meter, Model Picker & Local LLM Context Detection
Files
- [x] `Package.swift` — `.process("Resources")` on the `Helmtray` target
- [x] `Resources/models.json` — Anthropic / OpenAI / Google presets (13 models; no prices shipped)
- [x] `Models/AIModelProfile.swift` — id, name, shortName, provider, contextWindow, optional inputPricePerMillion;
      `custom:<tokens>` profiles; `4K` / `128K` / `1.05M` formatting
- [x] `Models/MCPProbeMetric.swift` — toolCount, estimatedTokens, configHash, probedAt, probeError (vault JSON)
- [x] `Models/ContextBudgetSnapshot.swift` — totals, ceilings, fillRatio, windowPercent, severity, warningLabel
- [x] `Models/MCPProbeTarget.swift` — stdio / http / unsupported endpoint from raw config; SHA-256 of
      `command` + `args` + `url` so a server shared by several clients is probed and counted once
- [x] `Services/ModelCatalogService.swift` — bundled catalog + `~/Library/Application Support/Helmtray/models.json`
      override merged by id; safe bundle lookup (no `Bundle.module` trap) with a Sonnet 5.5 fallback
- [x] `Services/LocalLLMDetectorService.swift` — Ollama `/api/ps`, LM Studio `/api/v0/models`
      (`loaded_context_length` over `max_context_length`), llama.cpp `/props`; concurrent, 800 ms, silent on failure
- [x] `Services/MCPTokenProbeService.swift` — protocol + impl, 6 s hard timeout, error → `Unavailable` metric
- [x] `Services/StdioMCPProbe.swift` — `posix_spawn` in its own process group, env merged over an extended
      `PATH`, newline JSON-RPC `initialize` → `notifications/initialized` → paginated `tools/list`,
      then SIGTERM → SIGKILL to the whole group and reap (no orphans, no SIGPIPE)
- [x] `Services/HTTPMCPProbe.swift` — stateless `2026-07-28` POST first; on 4xx/JSON-RPC rejection falls back to
      the `2025-11-25` session handshake (`Mcp-Session-Id`, best-effort `DELETE`); JSON and SSE bodies; 401/403 → needs sign-in
- [x] `Services/MCPJSONRPC.swift` — pure builders, response matching, SSE framing, `max(1, bytes / 4)` estimate
- [x] `Services/ContextBudgetCalculator.swift` — `min(10% window, 25K)` + 40-tool dual guardrail, severity,
      warning pill, heaviest-first trim plan
- [x] `Services/MCPVaultStore.swift` — `probeMetrics` + `selectedModels` (per project, `*` = All Projects);
      single shared instance (`MCPVaultStore.shared`) so writers never clobber each other
- [x] `ViewModels/MCPViewModel.swift` (+ `MCPViewModel+Budget.swift`) — probe queue (max 2 concurrent, off main),
      model picker state, budget scoped to the client filter, heaviest-first sorting, Trim Unused / Undo Trim
- [x] `Views/MCPs/ContextBudgetCardView.swift` — label, model pill menu (+ local + Custom…), warning pill,
      refresh, bold stats, severity bar, math tooltip
- [x] `Views/MCPs/MCPsTabView.swift` — budget card, heaviest-first rows, savings footer + Trim Unused
- [x] `Views/MCPs/MCPRowView.swift` — `N tools · ~X.Xk tok` (· Off) subtitle, probing spinner, dimmed Off rows

Verification
- [x] `swift build` / `swift test` clean — 0 warnings, 143 tests
- [x] `ContextBudgetCalculatorTests` — 32K / 200K / 1M windows, 25K cap, 40-tool ceiling, pills, trim plan
- [x] `LocalLLMDetectorTests` — Ollama (default 4096), LM Studio (`loaded_context_length` wins, unloaded and
      embedding models skipped), llama.cpp, garbage ignored; `ModelCatalogTests` — bundle, override, fallback
- [x] `MCPTokenProbeTests` — plain JSON + SSE `data:` frames, id matching, errors, estimate math, config hash
- [x] Live probes: real stdio server (pagination, SIGTERM-ignoring server SIGKILLed, silent server timed out —
      leader and grandchild verified gone), real HTTP server (stateless, session fallback over SSE, 401, unreachable)
- [x] `MCPBudgetViewModelTests` — dedupe across clients, ordering, Trim/Undo, per-project model persistence,
      project servers only probed on manual refresh, failure caching, stored metrics reused
- [ ] Manual (user): MCPs tab shows the card with real tool counts; picker switches models; Trim Unused / Undo
- [ ] Manual (user): `ps -A | grep <mcp-command>` shows no leftover probe processes after a refresh

## Phase 7 — Agent Approval & Elicitation Inbox, Risk Classifier & Notifications
Files
- [x] `Models/ApprovalRequest.swift` — id, kind (permission / skillShell / elicitation), sourceAgent, sessionID, cwd,
      repoName, branch, toolName, payload (command / diff / file / json / elicitation), risk, createdAt, status;
      `ToolInvocation`, `HookDecision`
- [x] `Models/RiskAssessment.swift` — `RiskLevel` (.low / .medium / .high, ordered), `RiskAssessment(level, reasons)`
      (top-level reasons only), `RiskRuleSet` (safe prefixes, extra protected paths)
- [x] `Models/DiffPreview.swift` — unified diff lines with old/new line numbers, +/− counts, new-file flag
- [x] `Models/ElicitationSchema.swift` — typed string / number / integer / boolean / enum (`enum`+`enumNames`, `oneOf`)
      fields, required, defaults, validation; URL mode with highlighted host
- [x] `Services/ShellCommandTokenizer.swift` — pure quote/escape-aware splitter on `;` `&&` `||` `|` `&` newlines;
      recursive `$(…)`, backticks, `<(…)`, `sh -c '…'`; heredoc bodies and comments skipped; env/wrapper stripping
      (`sudo`, `env`, `command`, `xargs`, …); `-rf` → `-r`,`-f`; path args + redirects; `~`/`$HOME`/relative resolution
- [x] `Services/RiskClassifierService.swift` — protocol + deterministic 3-tier matrix (secrets, destructive ops,
      remote code / exfiltration, system & scope escape, inline interpreters, skill shell → high; side effects,
      sensitive repo config, MCP mutating tools, elicitations → medium; read-only / test / in-repo edits → low)
- [x] `Services/RiskRuleStore.swift` — `~/Library/Application Support/Helmtray/risk-rules.json`, mtime-cached,
      self-documenting template created on first "Open risk-rules.json", never overwrites user edits
- [x] `Services/DiffBuilderService.swift` — prefix/suffix trim + LCS (replace fallback for huge inputs), 3-line
      context hunks; `Edit` numbered from the snippet's real line, `Write` diffed against the file on disk (≤ 512 KB)
- [x] `Services/HookPayloadCodec.swift` — PermissionRequest / PreSkillShellCommand / Elicitation / Notification /
      Stop / StopFailure / SessionEnd decoding; exact allow / deny / block / accept / decline / cancel / `{}` outputs
- [x] `Services/ApprovalRequestFactory.swift` — repo (`RepoLocator`) + branch (`.git/HEAD`, no `git` process), risk, diff
- [x] `Services/HookBridgeServer.swift` — actor + `NWListener` on `127.0.0.1` only, ports 47821…47830 (last port
      persisted), 32-byte hex token in `bridge-token` (0600, constant-time compare, 401 on mismatch),
      `GET /v1/health`, continuation-held blocking requests, `{}` on timeout / hang-up / SessionEnd / quit
- [x] `Services/HookInstallerService.swift` — HTTP hooks for 6 events (`timeout` 240, SessionEnd 3) with the token
      header; only Helmtray entries touched, `settings.json.helmtray.bak` before the first write, atomic, uninstall
- [x] `Services/AgentNotificationService.swift` — `UNUserNotificationCenter` only behind the `.app` + bundle-id guard;
      `HELMTRAY_APPROVAL` (Allow / Deny destructive / Inspect foreground) & `HELMTRAY_ELICITATION` (Respond);
      delegate resolves the held hook straight from the banner; floating cards when unbundled or preferred
- [x] `ViewModels/InboxViewModel.swift` — pending queue grouped by repo · branch, ↑/↓ selection, ⌘⏎ (High Risk needs
      a second press within 4 s; a click allows), ⌘⌫ with optional reason, Terminal defer, elicitation submit /
      decline / cancel / open-URL, history (20 kept, 10 shown), hook install state, 7 simulation scenarios
- [x] `Views/Inbox/InboxTabView.swift`, `ApprovalCardView.swift`, `InlineDiffView.swift`, `ElicitationFormView.swift`,
      `FloatingAlertPanel.swift` (non-activating `NSPanel`, top-right, ≤ 3 stacked, Basso + flipped emphasis for High Risk)
- [x] `Views/PopoverRootView.swift`, `Components/TabBarView.swift` — 4 tabs, ⌘1–⌘4, amber Inbox badge;
      `App/HelmtrayApp.swift` — amber menu bar count badge, flush-on-quit (`applicationShouldTerminate` → `.terminateLater`)
- [x] `Components/HeaderBarView.swift` — Install / Update / Uninstall hooks, Floating Quick-Approve Cards toggle
      (default on), Open risk-rules.json
- [x] `scripts/bundle-app.sh` — `swift build` → `build/Helmtray.app` (`LSUIElement`, `com.helmtray.app`, resource
      bundle, ad-hoc signed)

Verification
- [x] `swift build` / `swift test` clean with `-warnings-as-errors` — 0 warnings, 192 tests
- [x] `RiskClassifierTests` + `ShellCommandTokenizerTests` — quoted `rm -rf` not flagged, chained `rm -f -r` caught,
      `$(cat .env.production)` caught, `../../.env` caught (Bash + Edit), `~/.zshrc` scope escape, `python3 -c`
      escalation, safe-prefix downgrade + protected-path escalation, full high / medium / low matrices, < 1 ms
- [x] `HookPayloadCodecTests` — all three blocking shapes (form + URL elicitation) and exact JSON outputs; factory
      repo / branch / diff line numbers; `DiffBuilderTests` — hunks, separate hunks, new files, edit offsets
- [x] `HookBridgeServerTests` (real localhost HTTP) — health, 401, 400, concurrent hold + exact Allow / Deny JSON,
      immediate SessionEnd + session expiry, timeout and flush `{}`, elicitation / skill round-trips, port fallback, token file
- [x] `HookInstallerTests` — lossless install → reinstall → uninstall round trip, `.helmtray.bak` = original bytes,
      missing file, invalid JSON never overwritten; `RiskRuleStoreTests`; `InboxViewModelTests`
- [x] `scripts/bundle-app.sh` executable; built `Helmtray.app` launched: `/v1/health` ok, 401 without token,
      SessionEnd in ~2 ms, held request answered `{}` on quit; unbundled binary shows floating cards without crashing
- [ ] Manual (user): Install hooks, start a new `claude` session, approve / deny from the Inbox, a banner and a floating card
- [ ] Manual (user): Simulate every scenario; check ⌘⏎ double-press on High Risk and the menu bar badge
