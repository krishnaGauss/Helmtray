import SwiftUI

/// Pending agent approvals grouped by project/branch, keyboard-driven:
/// `↑`/`↓` select · `⌘⏎` Allow (High Risk needs two presses) · `⌘⌫` Deny · `Space` expand.
struct InboxTabView: View {
    @Environment(AppState.self) private var appState
    @FocusState private var listFocused: Bool

    private var viewModel: InboxViewModel { appState.inbox }

    var body: some View {
        VStack(spacing: 0) {
            if let banner = viewModel.feedback.current {
                BannerView(kind: banner.kind, message: banner.message) { viewModel.feedback.dismiss() }
            }
            if viewModel.pending.isEmpty {
                ScrollView {
                    VStack(spacing: 10) {
                        EmptyStateView(
                            systemImage: AppTab.inbox.systemImage,
                            title: "Inbox zero",
                            message: "Claude Code approvals, MCP prompts and skill commands land here."
                        )
                        .padding(.bottom, -12)
                        HookSetupCard(viewModel: viewModel)
                        SimulateMenu(viewModel: viewModel, projectRoot: appState.activeProjectRoot, style: .prominent)
                    }
                    .padding(.vertical, 8)
                }
            } else {
                toolbar
                queue
            }
            RecentDecisionsDrawer(viewModel: viewModel)
        }
        .animation(.easeInOut(duration: 0.2), value: viewModel.feedback.current)
        .animation(.easeInOut(duration: 0.18), value: viewModel.pending.map(\.id))
        .background(shortcuts)
        .task { await viewModel.refreshHookStatus() }
    }

    // MARK: Queue

    private var toolbar: some View {
        HStack(spacing: 8) {
            BridgeIndicator(state: viewModel.bridgeState)
            Spacer(minLength: 4)
            SimulateMenu(viewModel: viewModel, projectRoot: appState.activeProjectRoot, style: .compact)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    private var queue: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(viewModel.groups, id: \.label) { group in
                        SectionHeader(systemImage: "arrow.triangle.branch", title: group.label, detail: "\(group.requests.count)")
                        ForEach(group.requests) { request in
                            card(request).id(request.id)
                        }
                    }
                }
                .padding(.bottom, 8)
            }
            .focusable()
            .focusEffectDisabled()
            .focused($listFocused)
            .onAppear { listFocused = true }
            .onKeyPress(.upArrow) { viewModel.moveSelection(by: -1); return .handled }
            .onKeyPress(.downArrow) { viewModel.moveSelection(by: 1); return .handled }
            .onKeyPress(.space) { viewModel.toggleSelectedExpanded(); return .handled }
            .onChange(of: viewModel.selectedID) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private func card(_ request: ApprovalRequest) -> some View {
        let id = request.id
        return ApprovalCardView(
            request: request,
            isSelected: viewModel.selected?.id == id,
            isExpanded: viewModel.isExpanded(id),
            isArmed: viewModel.armedHighRiskID == id,
            denyReason: Binding(get: { viewModel.denyReasons[id] ?? "" }, set: { viewModel.denyReasons[id] = $0 }),
            onSelect: { viewModel.selectedID = id; listFocused = true },
            onToggleExpand: { viewModel.toggleExpanded(id) },
            onAllow: { viewModel.allow(id) },
            onDeny: { viewModel.deny(id) },
            onTerminal: { viewModel.deferToTerminal(id) },
            onSubmitElicitation: { viewModel.submitElicitation(id, input: $0) },
            onOpenURL: { viewModel.openElicitationURL(id) },
            onDeclineElicitation: { viewModel.declineElicitation(id) },
            onCancelElicitation: { viewModel.cancelElicitation(id) }
        )
    }

    /// `⌘⏎` / `⌘⌫` act on the selected card, even while a deny-reason field has focus.
    private var shortcuts: some View {
        ZStack {
            Button("Allow selected") { viewModel.allowSelectedFromKeyboard() }
                .keyboardShortcut(.return, modifiers: .command)
            Button("Deny selected") { viewModel.denySelected() }
                .keyboardShortcut(.delete, modifiers: .command)
        }
        .buttonStyle(.plain)
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .disabled(viewModel.pending.isEmpty)
    }
}

// MARK: - Hook setup

/// One-click install of the Claude Code HTTP hooks, with a live bridge indicator.
struct HookSetupCard: View {
    let viewModel: InboxViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Claude Code hooks", systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                BridgeIndicator(state: viewModel.bridgeState)
            }
            Text(statusText)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                switch viewModel.hookStatus {
                case .installed:
                    Label("Installed", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.green)
                    Spacer()
                    Button("Uninstall Hooks") { Task { await viewModel.uninstallHooks() } }
                case .outdated:
                    Spacer()
                    Button("Update Hooks") { Task { await viewModel.installHooks() } }
                        .buttonStyle(.borderedProminent)
                default:
                    Spacer()
                    Button("Install Claude Code Hooks") { Task { await viewModel.installHooks() } }
                        .buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.small)
            .disabled(viewModel.isUpdatingHooks || viewModel.bridgeState.port == nil)
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.08)))
        .padding(.horizontal, 12)
    }

    private var statusText: String {
        switch viewModel.hookStatus {
        case .installed:
            "Approvals from new Claude Code sessions route here. Unanswered prompts fall back to the terminal."
        case .outdated:
            "Helmtray's hooks point at an old port or token. Update them to reconnect."
        case let .error(message):
            message
        case .notInstalled:
            "Adds HTTP hooks to ~/.claude/settings.json (backed up first; your other hooks and settings stay untouched)."
        }
    }
}

/// `● Bridge listening · :47821`
struct BridgeIndicator: View {
    let state: InboxViewModel.BridgeState

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .help(help)
    }

    private var color: Color {
        switch state {
        case .listening: .green
        case .starting: .orange
        case .stopped, .failed: .red
        }
    }

    private var text: String {
        switch state {
        case let .listening(port): "Bridge listening · :\(port)"
        case .starting: "Bridge starting…"
        case .stopped: "Bridge stopped"
        case .failed: "Bridge offline"
        }
    }

    private var help: String {
        if case let .failed(message) = state { return message }
        return "Local hook endpoint on 127.0.0.1 (token-protected)"
    }
}

/// "Simulate Approval ▾": every risk tier and card type in two clicks.
struct SimulateMenu: View {
    enum Style { case prominent, compact }

    let viewModel: InboxViewModel
    let projectRoot: String?
    let style: Style

    var body: some View {
        Menu {
            ForEach(SimulationScenario.allCases) { scenario in
                Button(scenario.rawValue) { Task { await viewModel.simulate(scenario, projectRoot: projectRoot) } }
            }
        } label: {
            Label("Simulate Approval", systemImage: "wand.and.stars")
                .font(.system(size: style == .compact ? 10.5 : 11))
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .help("Add a fake request to try cards, notifications and shortcuts")
    }
}

// MARK: - History

/// Collapsible log of the last 10 decisions.
struct RecentDecisionsDrawer: View {
    let viewModel: InboxViewModel
    @State private var isOpen = false

    var body: some View {
        if !viewModel.history.isEmpty {
            VStack(spacing: 0) {
                Divider()
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { isOpen.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .frame(width: 10)
                        Text("RECENT DECISIONS")
                        Spacer()
                        Text("\(viewModel.recentHistory.count)")
                            .font(.system(size: 10, design: .monospaced))
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)

                if isOpen {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(viewModel.recentHistory) { request in
                                HistoryRow(request: request)
                            }
                        }
                    }
                    .frame(maxHeight: 150)
                }
            }
        }
    }
}

private struct HistoryRow: View {
    let request: ApprovalRequest

    var body: some View {
        HStack(spacing: 6) {
            Text((request.resolvedAt ?? request.createdAt).formatted(date: .omitted, time: .shortened))
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(width: 52, alignment: .leading)
            Circle()
                .fill(request.risk.level.tint)
                .frame(width: 6, height: 6)
            VStack(alignment: .leading, spacing: 0) {
                Text(request.headline)
                    .font(.system(size: 10.5, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(request.projectLabel)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(request.status.verdict)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(verdictColor)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 3)
        .help(verdictHelp)
    }

    private var verdictColor: Color {
        switch request.status {
        case .allowed, .accepted: .green
        case .denied, .declined: .red
        case .pending, .deferred, .expired, .cancelled: .secondary
        }
    }

    private var verdictHelp: String {
        if case let .denied(reason?) = request.status { return "Denied: \(reason)" }
        return request.risk.summary(toolName: request.toolName)
    }
}
