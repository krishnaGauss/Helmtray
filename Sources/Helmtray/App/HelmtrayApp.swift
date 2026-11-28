import AppKit
import SwiftUI

/// Entry point. Helmtray lives only in the menu bar: no Dock icon, no main window.
@main
struct HelmtrayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appState: AppState

    init() {
        let state = AppState()
        state.start()
        _appState = State(initialValue: state)
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverRootView()
                .environment(appState)
        } label: {
            Image(systemName: "helm")
                .accessibilityLabel("Helmtray")
        }
        .menuBarExtraStyle(.window)
    }
}

/// Applies `LSUIElement`-style behaviour at runtime, since a bare SwiftPM
/// executable has no Info.plist to declare it.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
    }
}
