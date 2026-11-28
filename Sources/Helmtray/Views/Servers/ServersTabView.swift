import SwiftUI

/// Servers grouped by Git project, followed by a collapsible "Other Ports" section.
struct ServersTabView: View {
    @Environment(AppState.self) private var appState
    @State private var showsOtherPorts = false

    private var viewModel: ServersViewModel { appState.servers }

    var body: some View {
        let query = appState.searchText
        let sections = viewModel.sections(query: query, projectRoot: appState.activeProjectRoot)

        VStack(spacing: 0) {
            if let message = viewModel.errorMessage {
                BannerView(kind: .error, message: message) { viewModel.errorMessage = nil }
            }
            if !viewModel.hasLoaded {
                ProgressView().controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if sections.isEmpty {
                emptyState(query: query)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list(sections, expandOther: showsOtherPorts || !query.isEmpty)
            }
        }
    }

    private func list(_ sections: ServersViewModel.Sections, expandOther: Bool) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(sections.projects) { project in
                    SectionHeader(
                        systemImage: "folder",
                        title: project.name,
                        detail: DevServer.formatMemory(kilobytes: project.totalRSSKilobytes)
                    )
                    rows(project.servers)
                }
                if !sections.other.isEmpty {
                    otherPortsHeader(count: sections.other.count, expanded: expandOther)
                    if expandOther { rows(sections.other) }
                }
            }
            .padding(.vertical, 6)
        }
    }

    private func rows(_ servers: [DevServer]) -> some View {
        ForEach(servers) { server in
            ServerRowView(
                server: server,
                isStopping: viewModel.isStopping(server),
                onOpen: { viewModel.open(server) },
                onCopy: { viewModel.copyAddress(server) },
                onStop: { Task { await viewModel.stop(server) } }
            )
        }
    }

    private func otherPortsHeader(count: Int, expanded: Bool) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) { showsOtherPorts.toggle() }
        } label: {
            SectionHeader(
                systemImage: expanded ? "chevron.down" : "chevron.right",
                title: "Other Ports",
                detail: "\(count)"
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!appState.searchText.isEmpty)
    }

    @ViewBuilder
    private func emptyState(query: String) -> some View {
        if query.isEmpty {
            EmptyStateView(
                systemImage: AppTab.servers.systemImage,
                title: appState.activeProjectRoot == nil ? "No dev servers running" : "Nothing running in \(appState.activeProjectTitle)",
                message: appState.activeProjectRoot == nil
                    ? "Listening localhost ports will appear here."
                    : "Start a dev server in this repo, or switch to All Projects."
            )
        } else {
            EmptyStateView(
                systemImage: "magnifyingglass",
                title: "No matches",
                message: "Nothing matches “\(query)”."
            )
        }
    }
}
