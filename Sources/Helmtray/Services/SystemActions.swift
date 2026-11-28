import AppKit

/// A yes/no question shown in a native alert.
struct ConfirmationRequest: Equatable, Sendable {
    let title: String
    let message: String
    let confirmTitle: String
    var isDestructive = true
}

/// Thin seam over AppKit side effects so view models stay unit-testable.
@MainActor
protocol SystemActionsProviding {
    func open(_ url: URL)
    func copyToPasteboard(_ string: String)
    func revealInFinder(_ url: URL)
    func openInTerminal(_ directory: URL)
    /// Blocks until the user answers; `true` only for an explicit confirm click.
    func confirm(_ request: ConfirmationRequest) -> Bool
    func chooseDirectory(prompt: String) -> URL?
}

@MainActor
struct SystemActions: SystemActionsProviding {
    func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    func copyToPasteboard(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openInTerminal(_ directory: URL) {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            return
        }
        NSWorkspace.shared.open([directory], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    func confirm(_ request: ConfirmationRequest) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = request.title
        alert.informativeText = request.message
        alert.alertStyle = request.isDestructive ? .critical : .warning
        let confirm = alert.addButton(withTitle: request.confirmTitle)
        confirm.hasDestructiveAction = request.isDestructive
        let cancel = alert.addButton(withTitle: "Cancel")
        // Cancel is the default (Return) so a stray keypress never deletes anything.
        confirm.keyEquivalent = ""
        cancel.keyEquivalent = "\r"
        return alert.runModal() == .alertFirstButtonReturn
    }

    func chooseDirectory(prompt: String) -> URL? {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }
}
