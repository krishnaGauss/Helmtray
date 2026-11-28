import AppKit
import SwiftUI

/// Reports whether the hosting window (the menu bar popover) is actually on screen.
/// `MenuBarExtra` keeps its window alive between openings, so `onAppear` isn't reliable;
/// window occlusion / key-state notifications are.
struct WindowVisibilityReader: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        TrackingView(onChange: onChange)
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.onChange = onChange
    }

    final class TrackingView: NSView {
        var onChange: @MainActor (Bool) -> Void
        private weak var observedWindow: NSWindow?

        init(onChange: @escaping @MainActor (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            if let observedWindow {
                center.removeObserver(self, name: nil, object: observedWindow)
            }
            observedWindow = window
            guard let window else {
                onChange(false)
                return
            }
            // Selector-based observers are removed automatically when the view deallocates.
            for name in [
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification,
            ] {
                center.addObserver(self, selector: #selector(windowStateChanged), name: name, object: window)
            }
            report()
        }

        @objc private func windowStateChanged(_ notification: Notification) {
            report()
        }

        private func report() {
            guard let window = observedWindow else { return }
            onChange(window.isVisible && window.occlusionState.contains(.visible))
        }
    }
}
