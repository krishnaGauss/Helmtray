import SwiftUI

/// High-density approval card: client/repo/branch header with wait timer, risk pill + reason strip,
/// command / diff / elicitation body, optional deny reason, and the action bar.
struct ApprovalCardView: View {
    let request: ApprovalRequest
    let isSelected: Bool
    let isExpanded: Bool
    let isArmed: Bool
    @Binding var denyReason: String
    let onSelect: () -> Void
    let onToggleExpand: () -> Void
    let onAllow: () -> Void
    let onDeny: () -> Void
    let onTerminal: () -> Void
    let onSubmitElicitation: ([String: String]) -> [String: String]
    let onOpenURL: () -> Void
    let onDeclineElicitation: () -> Void
    let onCancelElicitation: () -> Void

    @State private var showsDenyReason = false
    @FocusState private var reasonFocused: Bool

    private var isHigh: Bool { request.risk.level == .high }

    var body: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(request.risk.level.tint.opacity(isHigh ? 1 : 0.6))
                .frame(width: isHigh ? 3 : 2)
            VStack(alignment: .leading, spacing: 7) {
                header
                if request.kind != .elicitation {
                    RiskReasonStrip(risk: request.risk, toolName: request.toolName)
                }
                content
                if request.kind != .elicitation {
                    if showsDenyReason { denyReasonField }
                    actionBar
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.55) : (isHigh ? Color.red.opacity(0.3) : Color.primary.opacity(0.08)))
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onTapGesture(perform: onSelect)
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: request.kind == .elicitation ? "bubble.left.and.text.bubble.right" : "terminal")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Text(request.sourceAgent)
                .font(.system(size: 11, weight: .semibold))
            ToolPill(name: request.toolName, level: request.risk.level)
            if request.isSimulated {
                Text("SIM")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.5)))
                    .help("Simulated: no agent is waiting")
            }
            Spacer(minLength: 4)
            RiskPill(level: request.risk.level)
            WaitTimerText(request: request)
            Button(action: onToggleExpand) {
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help(isExpanded ? "Collapse (Space)" : "Expand (Space)")
        }
    }

    // MARK: Body

    @ViewBuilder
    private var content: some View {
        switch request.payload {
        case let .command(command, description):
            VStack(alignment: .leading, spacing: 3) {
                CommandBox(command: command, lineLimit: isExpanded ? nil : 4)
                if let description, isExpanded {
                    Text(description).font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
        case let .diff(diff):
            InlineDiffView(diff: diff, maxLines: isExpanded ? 60 : 8)
        case let .file(path):
            CommandBox(command: path, lineLimit: 2)
        case let .json(json):
            CommandBox(command: json, lineLimit: isExpanded ? nil : 5)
        case let .elicitation(elicitation):
            ElicitationFormView(
                request: elicitation,
                onSubmit: onSubmitElicitation,
                onOpenURL: onOpenURL,
                onDecline: onDeclineElicitation,
                onCancel: onCancelElicitation
            )
        }
        if isExpanded {
            Text(request.cwd)
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.head)
                .textSelection(.enabled)
        }
    }

    private var denyReasonField: some View {
        TextField("Reason for Claude (optional), then ⌘⌫", text: $denyReason)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 11))
            .controlSize(.small)
            .focused($reasonFocused)
            .onSubmit(onDeny)
            .onAppear { reasonFocused = true }
    }

    // MARK: Actions

    private var actionBar: some View {
        HStack(spacing: 6) {
            Button(action: onTerminal) {
                Label("Terminal", systemImage: "terminal")
            }
            .buttonStyle(.borderless)
            .help("Answer in Claude Code's terminal prompt instead")
            Button {
                showsDenyReason.toggle()
            } label: {
                Image(systemName: "text.bubble")
            }
            .buttonStyle(.borderless)
            .help("Add a reason to the denial")
            Spacer(minLength: 4)
            if isArmed {
                Text("⌘⏎ again")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.red)
                    .transition(.opacity)
            }
            if isHigh {
                Button("Allow", action: onAllow)
                    .buttonStyle(.bordered)
                    .foregroundStyle(.secondary)
                    .help("High Risk: click to allow, or press ⌘⏎ twice")
                Button("Deny ⌘⌫", action: onDeny)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            } else {
                Button("Deny ⌘⌫", action: onDeny)
                    .buttonStyle(.bordered)
                Button("Allow ⌘⏎", action: onAllow)
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
            }
        }
        .font(.system(size: 11))
        .controlSize(.small)
    }
}
