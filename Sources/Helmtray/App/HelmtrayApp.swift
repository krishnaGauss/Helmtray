import AppKit
import SwiftUI

/// Entry point. Helmtray lives only in the menu bar: no Dock icon, no main window.
@main
struct HelmtrayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appState: AppState

    init() {
        let state = AppState(inbox: .live())
        state.start()
        AppDelegate.beforeTermination = { await state.inbox.flushForTermination() }
        _appState = State(initialValue: state)
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverRootView()
                .environment(appState)
        } label: {
            MenuBarLabel()
                .environment(appState)
        }
        .menuBarExtraStyle(.window)
    }
}

/// The helm icon, plus an amber pending-count badge while approvals are waiting.
private struct MenuBarLabel: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let count = appState.inbox.pendingCount
        if count > 0 {
            Image(nsImage: MenuBarBadge.image(count: count))
                .accessibilityLabel("Helmtray, \(count) pending approval\(count == 1 ? "" : "s")")
        } else {
            Image(systemName: "helm")
                .accessibilityLabel("Helmtray")
        }
    }
}

/// Draws `helm` + an amber count capsule. Non-template so the amber survives; the helm itself is drawn
/// in `labelColor`, resolved at draw time against the menu bar's light/dark appearance.
/// Not `@MainActor`: AppKit may invoke the drawing handler off the main thread.
enum MenuBarBadge {
    static func image(count: Int) -> NSImage {
        let text = count > 9 ? "9+" : "\(count)"
        let font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let badgeWidth = max(13, ceil(textSize.width) + 7)
        let size = NSSize(width: 18 + 2 + badgeWidth, height: 18)

        let image = NSImage(size: size, flipped: false) { _ in
            let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor.labelColor]))
            if let helm = NSImage(systemSymbolName: "helm", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                let helmSize = helm.size
                helm.draw(in: NSRect(x: (18 - helmSize.width) / 2, y: (18 - helmSize.height) / 2,
                                     width: helmSize.width, height: helmSize.height))
            }
            let badge = NSRect(x: 20, y: 2.5, width: badgeWidth, height: 13)
            NSColor.systemOrange.setFill()
            NSBezierPath(roundedRect: badge, xRadius: 6.5, yRadius: 6.5).fill()
            (text as NSString).draw(
                at: NSPoint(x: badge.midX - textSize.width / 2, y: badge.midY - textSize.height / 2),
                withAttributes: attributes
            )
            return true
        }
        image.isTemplate = false
        return image
    }
}

/// Opens the `MenuBarExtra` window programmatically (Inspect on a banner / floating card).
/// SwiftUI has no API for this, so it clicks the status item's button when AppKit exposes it.
@MainActor
enum MenuBarOpener {
    static func openPopover() {
        let selector = NSSelectorFromString("statusItem")
        for window in NSApp.windows where window.responds(to: selector) {
            if let item = window.value(forKey: "statusItem") as? NSStatusItem, let button = item.button {
                button.performClick(nil)
                return
            }
        }
    }
}

/// Applies `LSUIElement`-style behaviour at runtime (a bare SwiftPM executable has no Info.plist),
/// and answers every held hook request with `{}` before quitting so Claude Code never hangs.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var beforeTermination: (@MainActor () async -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let flush = Self.beforeTermination else { return .terminateNow }
        Self.beforeTermination = nil
        Task { @MainActor in
            await flush()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
