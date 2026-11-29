import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Helmtray

/// Renders the README screenshots, banner and app icon from the real SwiftUI views with demo data
/// (no personal paths, servers or projects). Off by default; run `scripts/render-assets.sh`.
@MainActor
@Suite("README assets", .serialized, .enabled(if: ProcessInfo.processInfo.environment["HELMTRAY_RENDER_ASSETS"] != nil))
struct ReadmeAssetTests {
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let imagesDir = repoRoot.appendingPathComponent("docs/images")
    static let iconsetDir = repoRoot.appendingPathComponent("build/AppIcon.iconset")

    // MARK: Icon & banner

    @Test("App icon (iconset + preview)")
    func appIcon() throws {
        try FileManager.default.createDirectory(at: Self.iconsetDir, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = points * scale
                let suffix = scale == 2 ? "@2x" : ""
                try Snapshot.art(AppIconArt(size: CGFloat(pixels)), size: CGSize(width: pixels, height: pixels), scale: 1)
                    .write(to: Self.iconsetDir.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
            }
        }
        try Snapshot.art(AppIconArt(size: 512), size: CGSize(width: 512, height: 512), scale: 1)
            .write(to: Self.imagesDir.appendingPathComponent("icon.png"))
    }

    @Test("Screenshots + banner")
    func screenshots() async throws {
        let demo = try await DemoWorld.make()
        defer { demo.cleanUp() }
        let state = demo.state

        state.selectedTab = .inbox
        let inbox = try Snapshot.popover(state, height: 520)
        try Snapshot.save(ShowcaseFrame(image: inbox), "inbox")

        let first = try #require(state.inbox.orderedPending.first)
        state.inbox.toggleExpanded(first.id)
        state.inbox.toggleExpanded(first.id)

        let highRisk = try #require(state.inbox.pending.first { $0.risk.level == .high && $0.toolName == "Bash" })
        try Snapshot.save(ShowcaseFrame(image: Snapshot.card(highRisk, selected: true)), "card-high-risk")
        if let form = state.inbox.pending.first(where: { if case .elicitation(let e) = $0.payload { e.mode == .form } else { false } }) {
            try Snapshot.save(ShowcaseFrame(image: Snapshot.card(form, selected: false)), "card-elicitation-form")
        }
        let link = try await demo.addURLElicitation()
        try Snapshot.save(ShowcaseFrame(image: Snapshot.card(link, selected: false)), "card-elicitation-url")

        let floatingHigh = try Snapshot.view(FloatingAlertCardView(request: highRisk, onAction: { _ in }, onHide: {}).frame(width: 340), width: 342)
        let edit = try #require(state.inbox.pending.first { if case .diff = $0.payload { true } else { false } })
        let floatingEdit = try Snapshot.view(FloatingAlertCardView(request: edit, onAction: { _ in }, onHide: {}).frame(width: 340), width: 342)
        try Snapshot.save(FloatingStack(cards: [floatingEdit, floatingHigh]), "floating-cards")

        state.selectedTab = .servers
        try Snapshot.save(ShowcaseFrame(image: Snapshot.popover(state, height: 460)), "servers")
        state.selectedTab = .mcps
        try Snapshot.save(ShowcaseFrame(image: Snapshot.popover(state, height: 520)), "mcps")
        state.selectedTab = .worktrees
        try Snapshot.save(ShowcaseFrame(image: Snapshot.popover(state, height: 420)), "worktrees")

        try Snapshot.save(MenuBarStrip(count: state.inbox.pendingCount), "menu-bar")

        let empty = try await DemoWorld.make(withRequests: false)
        defer { empty.cleanUp() }
        empty.state.selectedTab = .inbox
        try Snapshot.save(ShowcaseFrame(image: Snapshot.popover(empty.state, height: 470)), "inbox-setup")

        state.selectedTab = .inbox
        let bannerPopover = try Snapshot.popover(state, height: 520)
        let banner = BannerArt(popover: bannerPopover, floatingCard: nil)
        try Snapshot.art(banner, size: CGSize(width: 1280, height: 640), scale: 2)
            .write(to: Self.imagesDir.appendingPathComponent("banner.png"))
    }
}

// MARK: - Rendering

@MainActor
enum Snapshot {
    /// Pure drawing (no AppKit controls): `ImageRenderer`, transparent background.
    static func art<V: View>(_ view: V, size: CGSize, scale: CGFloat) throws -> Data {
        let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height).environment(\.colorScheme, .dark))
        renderer.scale = scale
        guard let image = renderer.cgImage else { throw SnapshotError.renderFailed }
        return try png(NSBitmapImageRep(cgImage: image))
    }

    /// Views with real AppKit-backed controls: hosted in an offscreen dark window and cached.
    static func view<V: View>(_ view: V, width: CGFloat, height: CGFloat? = nil) throws -> NSImage {
        let hosting = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        hosting.appearance = NSAppearance(named: .darkAqua)
        let fitting = hosting.fittingSize
        let size = CGSize(width: width, height: height ?? fitting.height)
        hosting.frame = CGRect(origin: .zero, size: size)

        // Key + active so prominent buttons keep their accent tint (inactive windows render them gray).
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.activate(ignoringOtherApps: true)
        let window = KeyWindow(contentRect: CGRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        for _ in 0..<6 {
            hosting.layoutSubtreeIfNeeded()
            hosting.display()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw SnapshotError.renderFailed }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        window.orderOut(nil)
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }

    /// The full popover (header, tabs, content, footer) on an opaque, rounded window background.
    static func popover(_ state: AppState, height: CGFloat) throws -> NSImage {
        let root = PopoverRootView()
            .environment(state)
            .frame(width: PopoverRootView.width, height: height)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
        return try view(root, width: PopoverRootView.width, height: height)
    }

    static func card(_ request: ApprovalRequest, selected: Bool) throws -> NSImage {
        let card = ApprovalCardView(
            request: request, isSelected: selected, isExpanded: false, isArmed: false, denyReason: .constant(""),
            onSelect: {}, onToggleExpand: {}, onAllow: {}, onDeny: {}, onTerminal: {},
            onSubmitElicitation: { _ in [:] }, onOpenURL: {}, onDeclineElicitation: {}, onCancelElicitation: {}
        )
        .padding(.vertical, 6)
        .frame(width: PopoverRootView.width)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        return try view(card, width: PopoverRootView.width)
    }

    static func save<V: View>(_ view: V, _ name: String) throws {
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize
        try art(view, size: size, scale: 2).write(to: ReadmeAssetTests.imagesDir.appendingPathComponent("\(name).png"))
    }

    static func png(_ rep: NSBitmapImageRep) throws -> Data {
        guard let data = rep.representation(using: .png, properties: [:]) else { throw SnapshotError.renderFailed }
        try FileManager.default.createDirectory(at: ReadmeAssetTests.imagesDir, withIntermediateDirectories: true)
        return data
    }
}

enum SnapshotError: Error { case renderFailed }

/// Reports itself as key/main so controls draw in their active (tinted) state even though a test
/// process can't become the active app under macOS 14's cooperative activation.
private final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    // AppKit's active-appearance queries (asset rendering only; never used by the app).
    @objc(_hasActiveAppearance) func helmtrayHasActiveAppearance() -> Bool { true }
    @objc(_hasActiveAppearanceIgnoringKeyFocus) func helmtrayHasActiveAppearanceIgnoringKeyFocus() -> Bool { true }
    @objc(hasKeyAppearance) func helmtrayHasKeyAppearance() -> Bool { true }
    @objc(_hasKeyAppearance) func helmtrayPrivateHasKeyAppearance() -> Bool { true }
}

/// Two floating cards stacked as they appear in the screen's top-right corner.
struct FloatingStack: View {
    let cards: [NSImage]

    var body: some View {
        VStack(spacing: 8) {
            ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
                Image(nsImage: card)
                    .resizable()
                    .frame(width: card.size.width, height: card.size.height)
                    .shadow(color: .black.opacity(0.45), radius: 16, y: 8)
            }
        }
        .padding(36)
        .background(LinearGradient(colors: [Brand.navy, Brand.teal.opacity(0.85)], startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}

/// A slice of a dark menu bar with Helmtray's amber pending badge.
struct MenuBarStrip: View {
    let count: Int

    var body: some View {
        HStack(spacing: 18) {
            Image(systemName: "wifi")
            Image(systemName: "battery.75percent")
            Image(nsImage: MenuBarBadge.image(count: count))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 5))
            Image(systemName: "magnifyingglass")
            Text("Tue 9:41 AM")
                .font(.system(size: 13, weight: .medium))
        }
        .font(.system(size: 14))
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .frame(height: 30)
        .background(Color(white: 0.13))
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Demo data

/// A believable, fictional machine: two repos with branches, dev servers, MCP clients, worktrees and agent requests.
@MainActor
struct DemoWorld {
    let state: AppState
    let root: URL
    let bridge: FakeBridge
    let storefront: String

    static func make(withRequests: Bool = true) async throws -> DemoWorld {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("helmtray-demo-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        func repo(_ name: String, branch: String) throws -> String {
            let path = root.appendingPathComponent("Code/\(name)")
            try FileManager.default.createDirectory(at: path.appendingPathComponent(".git"), withIntermediateDirectories: true)
            try Data("ref: refs/heads/\(branch)\n".utf8).write(to: path.appendingPathComponent(".git/HEAD"))
            return path.path
        }
        let storefront = try repo("storefront", branch: "feat/checkout")
        let docs = try repo("docs-site", branch: "main")
        let api = try repo("storefront-api", branch: "feat/payments")

        let servers = [
            DevServer(pid: 48_211, ports: [3000], processName: "node", command: "next dev", framework: "Next.js",
                      rssKilobytes: 412_000, workingDirectory: storefront, worktreeRoot: storefront, projectRoot: storefront),
            DevServer(pid: 48_390, ports: [8000], processName: "python3", command: "uvicorn app:api --reload", framework: "FastAPI",
                      rssKilobytes: 96_000, workingDirectory: api, worktreeRoot: api, projectRoot: storefront),
            DevServer(pid: 50_102, ports: [4321], processName: "node", command: "astro dev", framework: "Astro",
                      rssKilobytes: 188_000, workingDirectory: docs, worktreeRoot: docs, projectRoot: docs),
            DevServer(pid: 611, ports: [5432], processName: "postgres", command: "postgres -D /opt/homebrew/var/postgresql@16",
                      framework: "Postgres", rssKilobytes: 38_000, workingDirectory: nil, worktreeRoot: nil, projectRoot: nil),
            DevServer(pid: 640, ports: [6379], processName: "redis-server", command: "redis-server *:6379",
                      framework: "Redis", rssKilobytes: 9_800, workingDirectory: nil, worktreeRoot: nil, projectRoot: nil),
        ]
        let defaults = UserDefaults(suiteName: "helmtray-demo-\(UUID().uuidString)")!
        let serversVM = ServersViewModel(scanner: FakeScanner(servers), control: FakeProcessControl(), system: FakeSystemActions())

        let mcpEntries: [(MCPClient, String, Bool)] = [
            (.claudeCode, "github", true), (.claudeCode, "linear", true), (.claudeCode, "playwright", true),
            (.claudeCode, "postgres", true), (.cursor, "github", true), (.cursor, "sentry", true), (.cursor, "figma", false),
            (.claudeDesktop, "filesystem", true), (.claudeDesktop, "notion", true),
        ]
        let tools: [String: MCPToolsListing] = [
            "github": MCPToolsListing(toolCount: 41, estimatedTokens: 17_900),
            "linear": MCPToolsListing(toolCount: 23, estimatedTokens: 6_400),
            "playwright": MCPToolsListing(toolCount: 25, estimatedTokens: 8_700),
            "postgres": MCPToolsListing(toolCount: 6, estimatedTokens: 1_300),
            "sentry": MCPToolsListing(toolCount: 14, estimatedTokens: 4_100),
            "figma": MCPToolsListing(toolCount: 9, estimatedTokens: 3_200),
            "filesystem": MCPToolsListing(toolCount: 11, estimatedTokens: 2_600),
            "notion": MCPToolsListing(toolCount: 18, estimatedTokens: 5_900),
        ]
        let mcps = MCPViewModel.testing(service: DemoMCPService(entries: mcpEntries), prober: FakeProber(tools))

        let git = FakeGitService([
            storefront: [
                GitWorktree(path: storefront, repoRoot: storefront, head: "9f2c1ab", branch: "feat/checkout", isMain: true, isBare: false,
                            isDetached: false, isLocked: false, lockReason: nil, isPrunable: false, isDirty: true, changedFileCount: 4),
                GitWorktree(path: api, repoRoot: storefront, head: "3be77d0", branch: "feat/payments", isMain: false, isBare: false,
                            isDetached: false, isLocked: false, lockReason: nil, isPrunable: false, isDirty: false),
                GitWorktree(path: root.appendingPathComponent("Code/storefront-search").path, repoRoot: storefront, head: "c41a9e2",
                            branch: "spike/search", isMain: false, isBare: false, isDetached: false, isLocked: false, lockReason: nil,
                            isPrunable: false, isDirty: true, changedFileCount: 1),
            ],
            docs: [
                GitWorktree(path: docs, repoRoot: docs, head: "77ad012", branch: "main", isMain: true, isBare: false,
                            isDetached: false, isLocked: false, lockReason: nil, isPrunable: false, isDirty: false),
            ],
        ])
        let worktrees = WorktreesViewModel(service: git, system: FakeSystemActions(), defaults: defaults)

        let bridge = FakeBridge()
        let inbox = InboxViewModel(
            bridge: bridge, token: String(repeating: "ab", count: 32), installer: FakeInstaller(), notifier: FakeNotifier(),
            ruleStore: RiskRuleStore(fileURL: root.appendingPathComponent("rules.json")), system: FakeSystemActions(),
            defaults: defaults, factory: ApprovalRequestFactory(home: "/Users/dev", readFile: { _ in nil })
        )
        await inbox.start()

        let state = AppState(inbox: inbox, servers: serversVM, mcps: mcps, worktrees: worktrees, defaults: defaults)
        await state.refresh(full: true)
        for _ in 0..<50 where mcps.metrics.count < tools.count - 1 {
            try await Task.sleep(for: .milliseconds(20))
        }

        let world = DemoWorld(state: state, root: root, bridge: bridge, storefront: storefront)
        if withRequests {
            world.add(.permission(context(storefront), .edit(
                filePath: "app/checkout/summary.tsx",
                oldString: "export function Total({ cart }: Props) {\n  const total = cart.items.reduce(sum, 0)\n  return <Price value={total} />\n}",
                newString: "export function Total({ cart, coupon }: Props) {\n  const subtotal = cart.items.reduce(sum, 0)\n  const total = applyCoupon(subtotal, coupon)\n  return <Price value={total} strike={subtotal} />\n}"
            )), waited: 12)
            world.add(.permission(context(storefront), .bash(command: "git push --force origin feat/checkout", description: "Publish rebased branch")), waited: 41)
            world.add(.permission(context(docs), .bash(command: "cat .env.production | grep STRIPE_", description: nil)), waited: 7)
            world.add(.elicitation(HookContext(event: .elicitation, sessionID: "demo", cwd: docs), ElicitationRequest(
                serverName: "deploy-bot", message: "Where should this preview build go?", mode: .form,
                schema: SimulationScenario.elicitationForm.formSchema, url: nil)), waited: 3)
            world.state.inbox.selectedID = world.state.inbox.orderedPending.first?.id
        }
        return world
    }

    static func context(_ cwd: String) -> HookContext {
        HookContext(event: .permissionRequest, sessionID: "demo", cwd: cwd)
    }

    func add(_ hook: DecodedHook, waited seconds: TimeInterval) {
        let factory = ApprovalRequestFactory(home: "/Users/dev", readFile: { _ in nil })
        guard let request = factory.make(hook, rules: .empty, now: Date().addingTimeInterval(-seconds)) else { return }
        state.inbox.receive(request)
    }

    func addURLElicitation() async throws -> ApprovalRequest {
        let hook = DecodedHook.elicitation(HookContext(event: .elicitation, sessionID: "demo", cwd: storefront), ElicitationRequest(
            serverName: "linear", message: "Sign in to Linear so Claude can file the bug.", mode: .url, schema: .empty,
            url: URL(string: "https://linear.app/oauth/authorize?client_id=claude-code&scope=read,write")))
        let request = try #require(ApprovalRequestFactory(home: "/Users/dev", readFile: { _ in nil })
            .make(hook, rules: .empty, now: Date().addingTimeInterval(-5)))
        return request
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
    }
}

extension SimulationScenario {
    /// The form schema used by the "MCP Elicitation Form" scenario.
    var formSchema: ElicitationSchema {
        if case let .elicitation(_, request) = hook(cwd: "/") { return request.schema }
        return .empty
    }
}

/// MCP configs for several clients; the stdio command is the server name (matches `FakeProber`).
final class DemoMCPService: MCPConfigServicing {
    let entries: [(MCPClient, String, Bool)]

    init(entries: [(MCPClient, String, Bool)]) {
        self.entries = entries
    }

    func loadSnapshots(projectRoot: String?) async -> [MCPClientSnapshot] {
        let order: [MCPClient] = [.claudeCode, .cursor, .claudeDesktop]
        return order.map { client in
            let servers = entries.filter { $0.0 == client }.map { _, name, enabled in
                MCPServerEntry(name: name, client: client, transport: .stdio, summary: "npx -y @mcp/\(name)",
                               rawConfig: Data(#"{"command":"\#(name)"}"#.utf8), isEnabled: enabled)
            }
            return MCPClientSnapshot(client: client, configPath: "~/.config/\(client.id).json", servers: servers.sorted { $0.name < $1.name })
        }
    }

    func setEnabled(_ enabled: Bool, name: String, client: MCPClient) async throws -> URL? { nil }
    func loadClusters() async throws -> [MCPCluster] {
        [MCPCluster(name: "Frontend", serverIDs: [MCPServerEntry.makeID(client: .claudeCode, name: "playwright"),
                                                   MCPServerEntry.makeID(client: .cursor, name: "figma")])]
    }
    func saveClusters(_ clusters: [MCPCluster]) async throws {}
}
