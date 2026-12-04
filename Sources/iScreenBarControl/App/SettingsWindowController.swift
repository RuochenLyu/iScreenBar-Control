import AppKit
import SwiftUI

/// Owns the single settings window. The window and its SwiftUI tree exist only while it is open,
/// so the resident footprint of the menu bar agent is unchanged.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let store: LightStore
    private let loginItem = LoginItemController()
    private var window: NSWindow?

    init(store: LightStore) {
        self.store = store
        super.init()
    }

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        // An `LSUIElement` app is never activated by the system on its own.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: SettingsView(store: store, loginItem: loginItem))
        hosting.sizingOptions = [.preferredContentSize]

        let window = NSWindow(contentViewController: hosting)
        window.title = L10n.string("settings.window_title")
        // Fixed-size utility window: closable and minimizable, never resizable or zoomable.
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(hosting.view.fittingSize)
        window.center()
        return window
    }

    func windowWillClose(_ notification: Notification) {
        window?.delegate = nil
        window = nil
    }
}
