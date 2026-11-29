import SwiftUI

/// Compact monospace red/green diff: `+`/`-` gutter, line-capped with an expand toggle.
struct InlineDiffView: View {
    let diff: DiffPreview
    var maxLines = 10
    var showsHeader = true

    @State private var isExpanded = false

    private var visibleLines: [DiffLine] {
        isExpanded ? diff.lines : Array(diff.lines.prefix(maxLines))
    }

    private var hiddenCount: Int { max(0, diff.lines.count - maxLines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHeader { header }
            if diff.lines.isEmpty {
                Text("No changes")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .padding(6)
            } else {
                ForEach(visibleLines) { line in
                    DiffLineRow(line: line)
                }
                if hiddenCount > 0 {
                    Button(isExpanded ? "Show less" : "Show \(hiddenCount) more line\(hiddenCount == 1 ? "" : "s")") {
                        withAnimation(.easeOut(duration: 0.15)) { isExpanded.toggle() }
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 10, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.08)))
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: diff.isNewFile ? "doc.badge.plus" : "doc.text")
                .foregroundStyle(.secondary)
            Text(diff.fileName)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
            if diff.isNewFile {
                Text("new")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Text("+\(diff.addedCount)").foregroundStyle(.green)
            Text("−\(diff.removedCount)").foregroundStyle(.red)
        }
        .font(.system(size: 10, design: .monospaced))
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.04))
        .help(diff.filePath)
    }
}

private struct DiffLineRow: View {
    let line: DiffLine

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(line.kind == .hunk ? "" : line.marker)
                .frame(width: 12, alignment: .center)
                .foregroundStyle(markerColor)
            Text(line.text.isEmpty ? " " : line.text)
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(line.kind == .hunk ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            Spacer(minLength: 0)
        }
        .font(.system(size: 10, design: .monospaced))
        .padding(.vertical, 0.5)
        .padding(.trailing, 6)
        .background(background)
    }

    private var markerColor: Color {
        switch line.kind {
        case .added: .green
        case .removed: .red
        case .context, .hunk: .secondary
        }
    }

    private var background: Color {
        switch line.kind {
        case .added: Color.green.opacity(0.13)
        case .removed: Color.red.opacity(0.13)
        case .hunk: Color.blue.opacity(0.06)
        case .context: .clear
        }
    }
}

// MARK: - Shared risk styling

extension RiskLevel {
    /// Blue / amber / red.
    var tint: Color {
        switch self {
        case .low: .blue
        case .medium: .orange
        case .high: .red
        }
    }

    var systemImage: String {
        switch self {
        case .low: "checkmark.shield"
        case .medium: "exclamationmark.shield"
        case .high: "exclamationmark.octagon.fill"
        }
    }
}

/// `● High Risk` capsule.
struct RiskPill: View {
    let level: RiskLevel

    var body: some View {
        Label(level.title, systemImage: level.systemImage)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(level.tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(level.tint.opacity(0.14), in: Capsule())
            .fixedSize()
    }
}

/// Tool name capsule tinted by risk, e.g. `Bash`.
struct ToolPill: View {
    let name: String
    let level: RiskLevel

    var body: some View {
        Text(name)
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .lineLimit(1)
            .foregroundStyle(level == .high ? Color.red : level.tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background((level == .high ? Color.red : level.tint).opacity(0.12), in: Capsule())
            .fixedSize()
    }
}

/// `Touches .env · Bash` — human-readable reasons directly above the command.
struct RiskReasonStrip: View {
    let risk: RiskAssessment
    let toolName: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: risk.level == .high ? "exclamationmark.triangle.fill" : "info.circle")
            Text(risk.summary(toolName: toolName))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.system(size: 10, weight: risk.level == .high ? .semibold : .regular))
        .foregroundStyle(risk.level == .low ? AnyShapeStyle(.secondary) : AnyShapeStyle(risk.level.tint))
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(risk.level.tint.opacity(risk.level == .high ? 0.14 : 0.07), in: RoundedRectangle(cornerRadius: 5))
    }
}

/// Monospace, selectable command box.
struct CommandBox: View {
    let command: String
    var lineLimit: Int? = 6

    var body: some View {
        Text(command)
            .font(.system(size: 10.5, design: .monospaced))
            .lineLimit(lineLimit)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.08)))
    }
}

/// Live `m:ss` wait timer.
struct WaitTimerText: View {
    let request: ApprovalRequest

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(ApprovalRequest.formatWait(request.waitedSeconds(now: context.date)))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .help("Waiting since \(request.createdAt.formatted(date: .omitted, time: .standard))")
    }
}
