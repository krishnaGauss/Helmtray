import SwiftUI

/// Compact card at the top of the MCPs tab: model picker, warning pill, active load and a severity bar.
struct ContextBudgetCardView: View {
    let viewModel: MCPViewModel

    @State private var isEnteringCustom = false
    @State private var customText = ""
    @State private var customRejected = false
    @FocusState private var customFieldFocused: Bool

    var body: some View {
        let budget = viewModel.budget
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("CONTEXT BUDGET")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let warning = budget.warningLabel {
                    WarningPill(text: warning, severity: budget.severity)
                }
                modelPicker
                refreshControl
            }
            HStack(spacing: 8) {
                Text(budget.statsLabel)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
                    .fixedSize()
                if viewModel.unmeasuredActiveCount > 0 {
                    Text("+\(viewModel.unmeasuredActiveCount) unmeasured")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .fixedSize()
                }
                BudgetBar(fill: budget.fillRatio, severity: budget.severity)
            }
            .contentShape(Rectangle())
            .help(tooltip(budget))
            if isEnteringCustom { customField }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.06)))
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }

    // MARK: Model picker

    private var modelPicker: some View {
        let selected = viewModel.selectedModel
        return Menu {
            ForEach(providerGroups, id: \.provider) { group in
                Section(group.provider.displayName) {
                    ForEach(group.models) { model in modelButton(model, selected: selected) }
                }
            }
            if !viewModel.localModels.isEmpty {
                Section("Running Locally") {
                    ForEach(viewModel.localModels) { model in modelButton(model, selected: selected) }
                }
            }
            Divider()
            Button(selected.provider == .custom ? "✓ \(selected.name)…" : "Custom…") {
                customText = selected.provider == .custom ? "\(selected.contextWindow / 1000)" : ""
                customRejected = false
                isEnteringCustom = true
                customFieldFocused = true
            }
        } label: {
            HStack(spacing: 3) {
                Text(selected.pillTitle)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .bold))
            }
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .frame(maxWidth: 140)
            .background(Color.primary.opacity(0.08), in: Capsule())
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Model the budget is measured against: \(selected.name) · \(AIModelProfile.formatContext(selected.contextWindow)) window")
    }

    private func modelButton(_ model: AIModelProfile, selected: AIModelProfile) -> some View {
        Button {
            isEnteringCustom = false
            Task { await viewModel.selectModel(model) }
        } label: {
            let title = model.isLocal ? model.name : "\(model.name) · \(AIModelProfile.formatContext(model.contextWindow))"
            if model.id == selected.id {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private var providerGroups: [(provider: AIModelProfile.Provider, models: [AIModelProfile])] {
        var order: [AIModelProfile.Provider] = []
        var grouped: [AIModelProfile.Provider: [AIModelProfile]] = [:]
        for model in viewModel.cloudModels {
            if grouped[model.provider] == nil { order.append(model.provider) }
            grouped[model.provider, default: []].append(model)
        }
        return order.map { ($0, grouped[$0] ?? []) }
    }

    private var customField: some View {
        HStack(spacing: 6) {
            TextField("Context window in K tokens (e.g. 128), then Return", text: $customText)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11).monospacedDigit())
                .focused($customFieldFocused)
                .onSubmit(submitCustom)
                .onExitCommand { isEnteringCustom = false }
            if customRejected {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
                    .help("Enter a number between 1 and 100000")
            }
            Button {
                isEnteringCustom = false
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("Cancel")
        }
    }

    private func submitCustom() {
        let text = customText
        Task {
            if await viewModel.selectCustomContext(kiloTokens: text) {
                isEnteringCustom = false
            } else {
                customRejected = true
            }
        }
    }

    // MARK: Refresh

    @ViewBuilder
    private var refreshControl: some View {
        if viewModel.isProbingAny {
            ProgressView()
                .controlSize(.mini)
                .frame(width: 14, height: 14)
                .help("Measuring MCP servers…")
        } else {
            Button {
                Task { await viewModel.refreshBudget() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10, weight: .medium))
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Re-measure every MCP server (including this project's .mcp.json) and re-detect local models")
        }
    }

    // MARK: Tooltip

    private func tooltip(_ budget: ContextBudgetSnapshot) -> String {
        let model = viewModel.selectedModel
        let percent = String(format: "%.1f", budget.windowPercent)
        return """
        Upfront schema footprint (~\(percent)% of \(model.name) window). \
        Clients with deferred tool search load schemas on demand; upfront clients pay this full cost every turn.
        Guardrail: min(10% of \(AIModelProfile.formatContext(model.contextWindow)), 25k) = \
        \(budget.tokenBudgetCeiling.formatted()) tok, and \(budget.toolCountCeiling) tools · load \(Int((budget.fillRatio * 100).rounded()))%.
        """
    }
}

/// Compact amber/red pill such as `>40 tools`.
private struct WarningPill: View {
    let text: String
    let severity: ContextBudgetSnapshot.Severity

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .bold).monospacedDigit())
            .foregroundStyle(severity.tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(severity.tint.opacity(0.15), in: Capsule())
            .lineLimit(1)
            .fixedSize()
    }
}

/// Thin horizontal fill bar colored by severity.
private struct BudgetBar: View {
    let fill: Double
    let severity: ContextBudgetSnapshot.Severity

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(severity.tint.gradient)
                    .frame(width: fill > 0 ? max(4, proxy.size.width * fill) : 0)
            }
        }
        .frame(height: 5)
        .frame(minWidth: 40)
        .animation(.easeOut(duration: 0.25), value: fill)
        .accessibilityElement()
        .accessibilityLabel("Context budget")
        .accessibilityValue("\(Int((fill * 100).rounded())) percent")
    }
}

extension ContextBudgetSnapshot.Severity {
    var tint: Color {
        switch self {
        case .green: .green
        case .amber: .orange
        case .red: .red
        }
    }
}
