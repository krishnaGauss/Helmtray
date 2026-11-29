import AppKit
import SwiftUI

/// Non-activating panel that can take key status (so `⌘⏎` works) without bringing Helmtray forward.
private final class ToastPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Stacks up to 3 quick-approve cards in the top-right corner of the active screen.
@MainActor
final class FloatingAlertPanelController {
    static let maxVisible = 3
    static let width: CGFloat = 340
    static let margin: CGFloat = 12
    static let spacing: CGFloat = 8
    static let infoDuration: Duration = .seconds(5)

    var onAction: (@MainActor (UUID, NotificationAction) -> Void)?

    private struct Card {
        let id: UUID
        let panel: NSPanel
    }

    private var cards: [Card] = []
    /// Requests waiting for a free slot (more than 3 pending).
    private var queued: [ApprovalRequest] = []

    func show(_ request: ApprovalRequest) {
        guard !cards.contains(where: { $0.id == request.id }), !queued.contains(where: { $0.id == request.id }) else { return }
        guard cards.count < Self.maxVisible else {
            queued.append(request)
            return
        }
        if request.risk.level == .high { NSSound(named: "Basso")?.play() }
        let view = FloatingAlertCardView(
            request: request,
            onAction: { [weak self] action in self?.onAction?(request.id, action) },
            onHide: { [weak self] in self?.remove(request.id) }
        )
        present(id: request.id, view: AnyView(view))
    }

    func showInfo(title: String, body: String) {
        let id = UUID()
        let view = FloatingInfoCardView(title: title, message: body) { [weak self] in self?.remove(id) }
        present(id: id, view: AnyView(view))
        Task { [weak self] in
            try? await Task.sleep(for: Self.infoDuration)
            self?.remove(id)
        }
    }

    func remove(_ id: UUID) {
        queued.removeAll { $0.id == id }
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        let card = cards.remove(at: index)
        card.panel.orderOut(nil)
        card.panel.close()
        layout(animated: true)
        if cards.count < Self.maxVisible, !queued.isEmpty {
            show(queued.removeFirst())
        }
    }

    private func present(id: UUID, view: AnyView) {
        let hosting = NSHostingView(rootView: view.frame(width: Self.width))
        hosting.layoutSubtreeIfNeeded()
        let size = NSSize(width: Self.width, height: max(60, hosting.fittingSize.height))

        let panel = ToastPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isMovableByWindowBackground = false
        panel.contentView = hosting
        panel.setContentSize(size)

        cards.insert(Card(id: id, panel: panel), at: 0)
        layout(animated: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().alphaValue = 1
        }
    }

    /// Newest card on top; older ones slide down.
    private func layout(animated: Bool) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        var top = visible.maxY - Self.margin
        for card in cards {
            let size = card.panel.frame.size
            let frame = NSRect(x: visible.maxX - size.width - Self.margin, y: top - size.height, width: size.width, height: size.height)
            if animated {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.18
                    card.panel.animator().setFrame(frame, display: true)
                }
            } else {
                card.panel.setFrame(frame, display: true)
            }
            top = frame.minY - Self.spacing
        }
    }
}

/// The quick-approve toast: tool pill, repo + branch, wait timer, inline diff / command, Inspect · Deny · Allow.
/// High Risk cards get a red accent, a red reason strip, and the emphasis flipped onto Deny.
struct FloatingAlertCardView: View {
    let request: ApprovalRequest
    let onAction: (NotificationAction) -> Void
    let onHide: () -> Void

    private var isHigh: Bool { request.risk.level == .high }

    var body: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(isHigh ? Color.red : request.risk.level.tint.opacity(0.7))
                .frame(width: isHigh ? 4 : 3)
            VStack(alignment: .leading, spacing: 7) {
                header
                if request.risk.level != .low || !request.risk.reasons.isEmpty {
                    RiskReasonStrip(risk: request.risk, toolName: request.toolName)
                }
                content
                actions
            }
            .padding(10)
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isHigh ? Color.red.opacity(0.45) : Color.primary.opacity(0.1)))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .padding(1)
    }

    private var header: some View {
        HStack(spacing: 6) {
            ToolPill(name: request.toolName, level: request.risk.level)
            if isHigh { RiskPill(level: .high) }
            Text(request.projectLabel)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            WaitTimerText(request: request)
            Button(action: onHide) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Hide (stays in the Inbox)")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch request.payload {
        case let .command(command, _):
            CommandBox(command: command, lineLimit: 4)
        case let .diff(diff):
            InlineDiffView(diff: diff, maxLines: 8)
        case let .file(path):
            CommandBox(command: path, lineLimit: 2)
        case let .json(json):
            CommandBox(command: json, lineLimit: 4)
        case let .elicitation(elicitation):
            VStack(alignment: .leading, spacing: 3) {
                Text(elicitation.message)
                    .font(.system(size: 11))
                    .fixedSize(horizontal: false, vertical: true)
                if let host = elicitation.urlHost {
                    Text(host)
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 6) {
            Button("Inspect") { onAction(.inspect) }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
            Spacer(minLength: 4)
            if request.kind == .elicitation {
                Button("Decline") { onAction(.deny) }
                    .controlSize(.small)
                Button("Respond…") { onAction(.respond) }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
            } else if isHigh {
                // Emphasis flipped: Deny is the prominent (default) action, Allow is muted.
                Button("Allow") { onAction(.allow) }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .foregroundStyle(.secondary)
                Button("Deny") { onAction(.deny) }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .keyboardShortcut(.return, modifiers: .command)
            } else {
                Button("Deny") { onAction(.deny) }
                    .controlSize(.small)
                Button("Allow ⌘⏎") { onAction(.allow) }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }
}

/// Short-lived info toast (Stop / StopFailure / Notification) when banners aren't available.
struct FloatingInfoCardView: View {
    let title: String
    let message: String
    let onClose: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "helm")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            Spacer(minLength: 4)
            Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.1)))
        .padding(1)
    }
}
