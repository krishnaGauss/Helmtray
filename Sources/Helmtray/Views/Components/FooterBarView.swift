import SwiftUI

/// Bottom bar: live summary readout and the global "Stop All" action.
/// Stop All targets only servers inside Git projects and needs a second click to confirm.
struct FooterBarView: View {
    @Environment(AppState.self) private var appState
    @State private var isConfirmingStopAll = false
    @State private var revertTask: Task<Void, Never>?

    private var viewModel: ServersViewModel { appState.servers }

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(devCount > 0 ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 6, height: 6)
            Text(summary)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            stopAllButton
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .onChange(of: devCount) { _, count in
            if count == 0 { cancelConfirmation() }
        }
    }

    private var stopAllButton: some View {
        Button(role: .destructive) {
            if isConfirmingStopAll {
                cancelConfirmation()
                Task { await viewModel.stopAllProjectServers(in: appState.activeProjectRoot) }
            } else {
                beginConfirmation()
            }
        } label: {
            Text(isConfirmingStopAll ? "Stop \(devCount)?" : "Stop All")
                .frame(minWidth: 56)
        }
        .controlSize(.small)
        .tint(isConfirmingStopAll ? .red : nil)
        .buttonStyle(.bordered)
        .disabled(devCount == 0)
        .help(appState.activeProjectRoot == nil
            ? "Stop every server running inside a Git project"
            : "Stop every server running in \(appState.activeProjectTitle)")
    }

    private var scopedServers: [DevServer] { viewModel.projectServers(in: appState.activeProjectRoot) }

    private var devCount: Int { scopedServers.count }

    private var summary: String {
        let noun = devCount == 1 ? "dev server" : "dev servers"
        var parts = ["\(devCount) \(noun)"]
        if devCount > 0 {
            parts.append(DevServer.formatMemory(kilobytes: viewModel.rssKilobytes(of: scopedServers)))
        }
        if appState.activeProjectRoot == nil {
            let other = viewModel.servers.count - devCount
            if other > 0 { parts.append("\(other) other") }
        }
        return parts.joined(separator: " · ")
    }

    private func beginConfirmation() {
        isConfirmingStopAll = true
        revertTask?.cancel()
        revertTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { isConfirmingStopAll = false }
        }
    }

    private func cancelConfirmation() {
        revertTask?.cancel()
        revertTask = nil
        isConfirmingStopAll = false
    }
}
