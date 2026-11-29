import AppKit
import Foundation
import Observation

/// The slice of `HookBridgeServer` the Inbox uses (a seam for tests).
protocol HookBridging: Sendable {
    func setEventHandler(_ handler: @escaping @Sendable (BridgeEvent) async -> Void) async
    func start(preferredPort: UInt16?) async throws -> UInt16
    @discardableResult func resolve(_ id: UUID, with decision: HookDecision) async -> Bool
    func flushAll() async
}

extension HookBridgeServer: HookBridging {}

/// Canned requests for "Simulate Approval ▾", covering every risk tier and card type.
enum SimulationScenario: String, CaseIterable, Identifiable, Sendable {
    case editDiff = "Edit Diff"
    case safeBash = "Safe Test Bash"
    case envRead = "High-Risk .env Read"
    case forcePush = "Force Push"
    case skillShell = "MCP Skill Shell"
    case elicitationForm = "MCP Elicitation Form"
    case elicitationURL = "MCP Elicitation URL"

    var id: String { rawValue }

    func hook(cwd: String) -> DecodedHook {
        let permission = HookContext(event: .permissionRequest, sessionID: "simulated", cwd: cwd)
        switch self {
        case .editDiff:
            return .permission(permission, .edit(
                filePath: "Sources/App/Greeter.swift",
                oldString: "func greet(_ name: String) -> String {\n    \"Hello, \\(name)\"\n}",
                newString: "func greet(_ name: String, excited: Bool = false) -> String {\n    let greeting = \"Hello, \\(name)\"\n    return excited ? greeting + \"!\" : greeting\n}"
            ))
        case .safeBash:
            return .permission(permission, .bash(command: "swift test --parallel", description: "Run the test suite"))
        case .envRead:
            return .permission(permission, .bash(command: "cat .env.production | head -5", description: "Check production config"))
        case .forcePush:
            return .permission(permission, .bash(command: "git push --force origin main", description: "Push rewritten history"))
        case .skillShell:
            return .skillShell(HookContext(event: .preSkillShellCommand, sessionID: "simulated", cwd: cwd),
                               command: "npx vercel deploy --prod", skillName: "deploy")
        case .elicitationForm:
            let schema: [String: Any] = [
                "type": "object", "required": ["environment"],
                "properties": [
                    "environment": ["type": "string", "title": "Environment", "enum": ["staging", "production"],
                                    "enumNames": ["Staging", "Production"]],
                    "replicas": ["type": "integer", "title": "Replicas", "minimum": 1, "maximum": 10, "default": 2],
                    "notify": ["type": "boolean", "title": "Notify #deploys", "default": true],
                ],
            ]
            return .elicitation(HookContext(event: .elicitation, sessionID: "simulated", cwd: cwd), ElicitationRequest(
                serverName: "deploy-bot", message: "Where should this build go?", mode: .form,
                schema: ElicitationSchema.parse(schema), url: nil))
        case .elicitationURL:
            return .elicitation(HookContext(event: .elicitation, sessionID: "simulated", cwd: cwd), ElicitationRequest(
                serverName: "linear", message: "Sign in to Linear to continue", mode: .url, schema: .empty,
                url: URL(string: "https://linear.app/oauth/authorize?client_id=helmtray-demo&scope=read")))
        }
    }
}

/// Pending agent approvals and elicitations, the recent decision log, keyboard selection, and the
/// bridge / hook-install lifecycle.
@MainActor
@Observable
final class InboxViewModel {
    enum BridgeState: Equatable {
        case stopped
        case starting
        case listening(port: UInt16)
        case failed(String)

        var port: UInt16? { if case let .listening(port) = self { port } else { nil } }
    }

    static let historyLimit = 20
    static let visibleHistory = 10
    static let portDefaultsKey = "hookBridgePort"
    static let floatingCardsDefaultsKey = "floatingQuickApproveCards"
    static let armDuration: Duration = .seconds(4)

    private(set) var pending: [ApprovalRequest] = []
    private(set) var history: [ApprovalRequest] = []
    var selectedID: UUID?
    private(set) var expandedIDs: Set<UUID> = []
    /// Typed into each card's optional 1-line deny reason.
    var denyReasons: [UUID: String] = [:]
    /// High-risk item whose first ⌘⏎ was swallowed; a second ⌘⏎ within 4 s allows it.
    private(set) var armedHighRiskID: UUID?
    private(set) var bridgeState: BridgeState = .stopped
    private(set) var hookStatus: HookInstallStatus = .notInstalled
    private(set) var isUpdatingHooks = false
    var floatingCardsEnabled: Bool {
        didSet {
            defaults.set(floatingCardsEnabled, forKey: Self.floatingCardsDefaultsKey)
            notifier.prefersFloatingCards = floatingCardsEnabled
        }
    }
    let feedback: BannerState

    /// A banner / floating card's Inspect was pressed (AppState → Inbox tab + open the popover).
    @ObservationIgnored var onInspect: (() -> Void)?
    /// A new request arrived.
    @ObservationIgnored var onReceive: (() -> Void)?

    @ObservationIgnored private let bridge: (any HookBridging)?
    @ObservationIgnored private let token: String?
    @ObservationIgnored private let installer: any HookInstalling
    @ObservationIgnored private let notifier: any AgentNotifying
    @ObservationIgnored private let ruleStore: RiskRuleStore
    @ObservationIgnored private let system: any SystemActionsProviding
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let factory: ApprovalRequestFactory
    @ObservationIgnored private var armTask: Task<Void, Never>?
    @ObservationIgnored private var started = false

    init(
        bridge: (any HookBridging)?,
        token: String?,
        installer: any HookInstalling = HookInstallerService(),
        notifier: any AgentNotifying = AgentNotificationService(),
        ruleStore: RiskRuleStore = .shared,
        system: any SystemActionsProviding = SystemActions(),
        defaults: UserDefaults = .standard,
        factory: ApprovalRequestFactory = ApprovalRequestFactory(),
        bannerDuration: Duration = .seconds(4)
    ) {
        self.bridge = bridge
        self.token = token
        self.installer = installer
        self.notifier = notifier
        self.ruleStore = ruleStore
        self.system = system
        self.defaults = defaults
        self.factory = factory
        self.feedback = BannerState(duration: bannerDuration)
        floatingCardsEnabled = defaults.object(forKey: Self.floatingCardsDefaultsKey) as? Bool ?? true
        notifier.prefersFloatingCards = floatingCardsEnabled
        notifier.onAction = { [weak self] id, action in self?.handleNotificationAction(id, action) }
        if bridge == nil { bridgeState = .failed("Bridge token unavailable") }
    }

    /// The real wiring: token from Application Support, bridge on 127.0.0.1:47821…47830.
    static func live() -> InboxViewModel {
        guard let token = try? BridgeToken.loadOrCreate() else { return InboxViewModel(bridge: nil, token: nil) }
        return InboxViewModel(bridge: HookBridgeServer(token: token), token: token)
    }

    // MARK: Derived

    var pendingCount: Int { pending.count }

    var recentHistory: [ApprovalRequest] { Array(history.prefix(Self.visibleHistory)) }

    var isEmulatingFloatingOnly: Bool { !AgentNotificationService.isBundled }

    /// Pending items grouped by `repo · branch`, groups in first-arrival order.
    var groups: [(label: String, requests: [ApprovalRequest])] {
        var order: [String] = []
        var buckets: [String: [ApprovalRequest]] = [:]
        for request in pending {
            if buckets[request.projectLabel] == nil { order.append(request.projectLabel) }
            buckets[request.projectLabel, default: []].append(request)
        }
        return order.map { ($0, buckets[$0] ?? []) }
    }

    /// Display order (what ↑/↓ walks).
    var orderedPending: [ApprovalRequest] { groups.flatMap(\.requests) }

    var selected: ApprovalRequest? {
        pending.first { $0.id == selectedID } ?? orderedPending.first
    }

    func isExpanded(_ id: UUID) -> Bool { expandedIDs.contains(id) }

    // MARK: Lifecycle

    func start() async {
        guard !started else { return }
        started = true
        notifier.prepare()
        guard let bridge else { return }
        await bridge.setEventHandler { [weak self] event in
            await self?.handle(event)
        }
        bridgeState = .starting
        do {
            let preferred = (defaults.object(forKey: Self.portDefaultsKey) as? Int).flatMap { UInt16(exactly: $0) }
            let port = try await bridge.start(preferredPort: preferred)
            defaults.set(Int(port), forKey: Self.portDefaultsKey)
            bridgeState = .listening(port: port)
            await refreshHookStatus()
            // Keep installed hooks pointed at whichever port we actually got.
            if hookStatus == .outdated, let token { try? await installer.install(port: port, token: token); await refreshHookStatus() }
        } catch {
            bridgeState = .failed(error.localizedDescription)
        }
    }

    /// Quit: every held request gets `{}` so Claude Code falls back to its terminal prompt.
    func flushForTermination() async {
        await bridge?.flushAll()
    }

    // MARK: Bridge events

    func handle(_ event: BridgeEvent) {
        switch event {
        case let .pending(request):
            receive(request)
        case let .expired(id):
            finish(id, status: .expired, notifyBridge: nil)
        case let .informational(context, title, message):
            let repo = context.cwd.split(separator: "/").last.map(String.init) ?? "Claude Code"
            switch context.event {
            case .stop: notifier.announce(title: "Claude finished", body: message.map { "\(repo): \($0)" } ?? repo)
            case .stopFailure: notifier.announce(title: "Claude stopped with an error", body: message.map { "\(repo): \($0)" } ?? repo)
            case .notification: notifier.announce(title: title ?? "Claude Code", body: message ?? repo)
            default: break
            }
        }
    }

    func receive(_ request: ApprovalRequest) {
        guard !pending.contains(where: { $0.id == request.id }) else { return }
        pending.append(request)
        if selectedID == nil || !pending.contains(where: { $0.id == selectedID }) { selectedID = request.id }
        notifier.present(request)
        onReceive?()
    }

    // MARK: Selection

    func moveSelection(by offset: Int) {
        let ordered = orderedPending
        guard !ordered.isEmpty else { return }
        let current = ordered.firstIndex { $0.id == selected?.id } ?? 0
        selectedID = ordered[min(max(current + offset, 0), ordered.count - 1)].id
        disarm()
    }

    func toggleExpanded(_ id: UUID) {
        if expandedIDs.contains(id) { expandedIDs.remove(id) } else { expandedIDs.insert(id) }
    }

    func toggleSelectedExpanded() {
        if let id = selected?.id { toggleExpanded(id) }
    }

    // MARK: Decisions

    /// A click on Allow: always allowed (an explicit click is the confirmation).
    func allow(_ id: UUID) {
        guard let request = pending.first(where: { $0.id == id }) else { return }
        switch request.kind {
        case .permission, .skillShell: resolve(id, .allow)
        case .elicitation: break // forms submit their own content; URL mode needs the open click
        }
    }

    /// `⌘⏎`: allows the selection, but a High Risk item needs a second press within 4 s.
    func allowSelectedFromKeyboard() {
        guard let request = selected, request.kind != .elicitation else { return }
        if request.risk.level == .high, armedHighRiskID != request.id {
            arm(request.id)
            feedback.show(.info, "High Risk: press ⌘⏎ again to allow, or click Allow")
            return
        }
        allow(request.id)
    }

    func deny(_ id: UUID) {
        guard let request = pending.first(where: { $0.id == id }) else { return }
        switch request.kind {
        case .permission, .skillShell:
            let reason = denyReasons[id]?.trimmingCharacters(in: .whitespacesAndNewlines)
            resolve(id, .deny(reason: reason?.isEmpty == false ? reason : nil))
        case .elicitation:
            resolve(id, .elicitationDecline)
        }
    }

    func denySelected() {
        if let id = selected?.id { deny(id) }
    }

    /// "Terminal": hand the prompt back to Claude Code (`{}`).
    func deferToTerminal(_ id: UUID) {
        resolve(id, .deferToTerminal)
    }

    /// Validates and submits a form-mode elicitation. Returns field errors (nothing is sent) on failure.
    @discardableResult
    func submitElicitation(_ id: UUID, input: [String: String]) -> [String: String] {
        guard let request = pending.first(where: { $0.id == id }), case let .elicitation(elicitation) = request.payload
        else { return [:] }
        switch elicitation.schema.validate(input) {
        case let .success(content):
            resolve(id, .elicitationAccept(content: content))
            return [:]
        case let .failure(error):
            return error.fieldErrors
        }
    }

    /// URL mode: open the link only now (never pre-fetched), then report consent.
    func openElicitationURL(_ id: UUID) {
        guard let request = pending.first(where: { $0.id == id }), case let .elicitation(elicitation) = request.payload,
              let url = elicitation.url, ["https", "http"].contains(url.scheme?.lowercased() ?? "")
        else { return }
        system.open(url)
        resolve(id, .elicitationAccept(content: [:]))
    }

    func declineElicitation(_ id: UUID) { resolve(id, .elicitationDecline) }

    func cancelElicitation(_ id: UUID) { resolve(id, .elicitationCancel) }

    func clearHistory() { history.removeAll() }

    private func resolve(_ id: UUID, _ decision: HookDecision) {
        finish(id, status: decision.resultingStatus, notifyBridge: decision)
    }

    /// Moves a pending item to history; tells the bridge unless it already answered (expiry).
    private func finish(_ id: UUID, status: ApprovalStatus, notifyBridge decision: HookDecision?) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        let ordered = orderedPending
        let position = ordered.firstIndex { $0.id == id } ?? 0

        var request = pending.remove(at: index)
        request.status = status
        request.resolvedAt = Date()
        history.insert(request, at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
        denyReasons[id] = nil
        expandedIDs.remove(id)
        if armedHighRiskID == id { disarm() }
        notifier.dismiss(id)

        if selectedID == id {
            let remaining = orderedPending
            selectedID = remaining.isEmpty ? nil : remaining[min(position, remaining.count - 1)].id
        }
        if let decision, !request.isSimulated, let bridge {
            Task { await bridge.resolve(id, with: decision) }
        }
    }

    private func arm(_ id: UUID) {
        armedHighRiskID = id
        armTask?.cancel()
        armTask = Task { [weak self] in
            try? await Task.sleep(for: Self.armDuration)
            guard !Task.isCancelled else { return }
            self?.armedHighRiskID = nil
        }
    }

    private func disarm() {
        armTask?.cancel()
        armTask = nil
        armedHighRiskID = nil
    }

    private func handleNotificationAction(_ id: UUID, _ action: NotificationAction) {
        switch action {
        case .allow: allow(id)
        case .deny: deny(id)
        case .inspect, .respond:
            guard pending.contains(where: { $0.id == id }) else { return }
            selectedID = id
            expandedIDs.insert(id)
            onInspect?()
        }
    }

    // MARK: Simulation

    /// Adds a local request that exercises the full card + notification path without Claude Code.
    func simulate(_ scenario: SimulationScenario, projectRoot: String?) async {
        let cwd = projectRoot ?? (NSHomeDirectory() as NSString).appendingPathComponent("Code/demo-app")
        let rules = await ruleStore.rules()
        guard var request = factory.make(scenario.hook(cwd: cwd), rules: rules) else { return }
        request.isSimulated = true
        receive(request)
    }

    // MARK: Hooks & rules

    func refreshHookStatus() async {
        guard let port = bridgeState.port, let token else { return }
        hookStatus = await installer.status(port: port, token: token)
    }

    func installHooks() async {
        guard let port = bridgeState.port, let token else {
            feedback.show(.error, "The hook bridge isn't running")
            return
        }
        isUpdatingHooks = true
        defer { isUpdatingHooks = false }
        do {
            try await installer.install(port: port, token: token)
            await refreshHookStatus()
            feedback.show(.success, "Claude Code hooks installed · new sessions route approvals here")
        } catch {
            feedback.show(.error, error.localizedDescription)
        }
    }

    func uninstallHooks() async {
        isUpdatingHooks = true
        defer { isUpdatingHooks = false }
        do {
            try await installer.uninstall()
            await refreshHookStatus()
            feedback.show(.success, "Helmtray hooks removed from ~/.claude/settings.json")
        } catch {
            feedback.show(.error, error.localizedDescription)
        }
    }

    func openRiskRules() async {
        do {
            let url = try await ruleStore.ensureTemplate()
            system.open(url)
        } catch {
            feedback.show(.error, "Couldn't create risk-rules.json: \(error.localizedDescription)")
        }
    }
}
