import SwiftUI

/// One 44pt listening-process row. Calm at rest (RAM readout); actions appear on hover.
struct ServerRowView: View {
    let server: DevServer
    let isStopping: Bool
    let onOpen: () -> Void
    let onCopy: () -> Void
    let onStop: () -> Void

    @State private var isHovering = false

    static let height: CGFloat = 44

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(isStopping ? Color.orange : Color.green)
                .frame(width: 7, height: 7)

            VStack(alignment: .leading, spacing: 1) {
                Text(server.framework)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 4)
            trailing
            PortPillView(ports: server.ports)
        }
        .padding(.horizontal, 12)
        .frame(height: Self.height)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.primary.opacity(isHovering ? 0.06 : 0))
                .padding(.horizontal, 6)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) { isHovering = hovering }
        }
        .help(server.command)
    }

    private var subtitle: String {
        "\(server.locationName ?? server.processName) · PID \(server.pid)"
    }

    @ViewBuilder
    private var trailing: some View {
        if isStopping {
            ProgressView().controlSize(.small)
        } else if isHovering {
            HStack(spacing: 2) {
                if FrameworkDetector.isHTTP(label: server.framework) {
                    RowActionButton(systemImage: "safari", help: "Open in browser", action: onOpen)
                }
                RowActionButton(systemImage: "doc.on.doc", help: "Copy address", action: onCopy)
                RowActionButton(systemImage: "stop.circle", help: "Stop process", tint: .red, action: onStop)
            }
            .transition(.opacity)
        } else {
            Text(server.memoryDescription)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .transition(.opacity)
        }
    }
}

/// Small borderless icon button used in hover action clusters.
struct RowActionButton: View {
    let systemImage: String
    let help: String
    var tint: Color = .secondary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12))
                .foregroundStyle(tint)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(help)
    }
}
