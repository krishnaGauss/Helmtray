import AppKit
import SwiftUI

/// Top bar: project picker pill, inline search (⌘K), settings menu.
struct HeaderBarView: View {
    @Environment(AppState.self) private var appState
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            if appState.isSearchActive {
                searchField
            } else {
                projectPill
                Spacer(minLength: 0)
            }
            searchToggle
            settingsMenu
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .animation(.easeInOut(duration: 0.15), value: appState.isSearchActive)
    }

    // MARK: Project pill

    private var projectPill: some View {
        Menu {
            Picker("Project", selection: projectSelection) {
                Text("All Projects").tag(String?.none)
                if !appState.projects.isEmpty {
                    Divider()
                    ForEach(appState.projects) { project in
                        Text(menuTitle(for: project)).tag(Optional(project.rootPath))
                    }
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Add Repository…") {
                Task { await appState.addRepositoryAndSelect() }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: appState.activeProjectRoot == nil ? "helm" : "folder.fill")
                Text(appState.activeProjectTitle)
                    .lineLimit(1)
            }
            .font(.system(size: 12, weight: .semibold))
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .help(appState.activeProjectRoot ?? "Showing every project")
    }

    private var floatingCards: Binding<Bool> {
        Binding(get: { appState.inbox.floatingCardsEnabled }, set: { appState.inbox.floatingCardsEnabled = $0 })
    }

    private var projectSelection: Binding<String?> {
        Binding(get: { appState.activeProjectRoot }, set: { appState.selectProject($0) })
    }

    private func menuTitle(for project: ProjectContext) -> String {
        let count = project.servers.count
        return count == 0 ? project.name : "\(project.name)  ·  \(count) running"
    }

    // MARK: Search

    private var searchField: some View {
        @Bindable var state = appState
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Filter \(appState.selectedTab.title.lowercased())…", text: $state.searchText)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onAppear { searchFocused = true }
                .onKeyPress(.escape) {
                    appState.toggleSearch()
                    return .handled
                }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
    }

    private var searchToggle: some View {
        Button {
            appState.toggleSearch()
        } label: {
            Image(systemName: appState.isSearchActive ? "xmark.circle.fill" : "magnifyingglass")
        }
        .buttonStyle(.borderless)
        .help(appState.isSearchActive ? "Close search (⌘K / Esc)" : "Search (⌘K)")
    }

    // MARK: Settings

    private var settingsMenu: some View {
        Menu {
            Section("Agent Inbox") {
                switch appState.inbox.hookStatus {
                case .installed:
                    Button("Uninstall Claude Code Hooks") { Task { await appState.inbox.uninstallHooks() } }
                case .outdated:
                    Button("Update Claude Code Hooks") { Task { await appState.inbox.installHooks() } }
                default:
                    Button("Install Claude Code Hooks") { Task { await appState.inbox.installHooks() } }
                        .disabled(appState.inbox.bridgeState.port == nil)
                }
                Toggle("Floating Quick-Approve Cards", isOn: floatingCards)
                Button("Open risk-rules.json") { Task { await appState.inbox.openRiskRules() } }
            }
            Divider()
            Text("⌘1–⌘4 switch tabs · ⌘K search")
            Divider()
            Button("Quit Helmtray") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        } label: {
            Image(systemName: "gearshape")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Settings")
    }
}
