import AppKit
import Observation
import ServiceManagement
import SwiftUI

/// Hosting view that handles the first click even when the popover window is not key yet.
/// `NSApp.activate()` is cooperative on macOS 14+, so the app may still be inactive when the
/// popover appears; without this the first click is swallowed to activate the window.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Owns the `NSStatusItem`, lazy `NSPopover` with app-managed dismissal, and shared `NSMenu`
///.
@MainActor
final class StatusBarController: NSObject, NSPopoverDelegate {
    private enum IconState: Equatable {
        case on
        case off
        case disconnected

        var assetName: String {
            switch self {
            case .on: return "MenuBarIconOn"
            case .off: return "MenuBarIconOff"
            case .disconnected: return "MenuBarIconDisconnected"
            }
        }
    }

    private let store: LightStore
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private let sharedMenu: NSMenu

    private var currentIconState: IconState?
    private var cachedIcons: [String: NSImage] = [:]

    private var globalMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var dismissalObservers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    /// Uptime of the last dismissal that was not caused by the status button's own action.
    private var lastAutomaticDismissal: TimeInterval = 0

    private let powerMenuItem = NSMenuItem()
    private let sleepSyncMenuItem = NSMenuItem()
    private let cameraSyncMenuItem = NSMenuItem()
    private let loginMenuItem = NSMenuItem()
    private let aboutMenuItem = NSMenuItem()
    private let quitMenuItem = NSMenuItem()

    init(store: LightStore) {
        self.store = store
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.popover = NSPopover()
        self.sharedMenu = NSMenu()
        super.init()

        configurePopover()
        configureMenu()
        configureStatusButton()
        observeStatusIcon()
    }

    // MARK: - Setup

    private func configurePopover() {
        // Dismissal is managed here, not by `.transient`: transient popovers race with the status
        // button's own mouse-up action and stop tracking outside clicks after a nested menu session.
        popover.behavior = .applicationDefined
        // No animation, so `isShown` is always accurate and rapid toggling never hits a
        // half-closed popover.
        popover.animates = false
        popover.delegate = self
        popover.contentSize = NSSize(
            width: PopoverContentView.popoverWidth,
            height: PopoverContentView.popoverHeight
        )
        // `NSHostingController` is allocated on demand when shown and released on close so
        // resident background memory at login stays minimal.
    }

    private func ensurePopoverContentLoaded() {
        guard popover.contentViewController == nil else { return }
        let rootView = PopoverContentView(store: store) { [weak self] anchorView in
            self?.popUpSharedMenu(from: anchorView)
        }
        let controller = NSViewController()
        controller.view = FirstMouseHostingView(rootView: rootView)
        popover.contentViewController = controller
    }

    private func configureMenu() {
        sharedMenu.autoenablesItems = false

        powerMenuItem.target = self
        powerMenuItem.action = #selector(handleMenuTogglePower)
        sharedMenu.addItem(powerMenuItem)

        sharedMenu.addItem(.separator())

        sleepSyncMenuItem.target = self
        sleepSyncMenuItem.action = #selector(handleMenuToggleSleepSync)
        sharedMenu.addItem(sleepSyncMenuItem)

        cameraSyncMenuItem.target = self
        cameraSyncMenuItem.action = #selector(handleMenuToggleCameraSync)
        sharedMenu.addItem(cameraSyncMenuItem)

        loginMenuItem.target = self
        loginMenuItem.action = #selector(handleMenuLoginItem)
        sharedMenu.addItem(loginMenuItem)

        sharedMenu.addItem(.separator())

        aboutMenuItem.target = self
        aboutMenuItem.action = #selector(handleMenuAbout)
        sharedMenu.addItem(aboutMenuItem)

        quitMenuItem.target = self
        quitMenuItem.action = #selector(handleMenuQuit)
        quitMenuItem.keyEquivalent = "q"
        quitMenuItem.keyEquivalentModifierMask = [.command]
        sharedMenu.addItem(quitMenuItem)
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(handleStatusItemClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.toolTip = L10n.string("statusitem.tooltip")
        // State is expressed by shape, never by opacity.
        button.appearsDisabled = false
        updateStatusIcon(isConnected: store.isConnected, isPowerOn: store.isPowerOn)
    }

    // MARK: - Reactive Status Item Icon

    private func observeStatusIcon() {
        withObservationTracking {
            updateStatusIcon(isConnected: store.isConnected, isPowerOn: store.isPowerOn)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeStatusIcon()
            }
        }
    }

    private func updateStatusIcon(isConnected: Bool, isPowerOn: Bool) {
        let nextState: IconState
        if !isConnected {
            nextState = .disconnected
        } else if isPowerOn {
            nextState = .on
        } else {
            nextState = .off
        }
        guard nextState != currentIconState, let button = statusItem.button else {
            return
        }
        currentIconState = nextState
        button.image = iconImage(named: nextState.assetName)
        button.alphaValue = 1.0
        button.appearsDisabled = false
    }

    private func iconImage(named name: String) -> NSImage? {
        if let cached = cachedIcons[name] {
            return cached
        }
        guard let image = NSImage(named: name) else { return nil }
        image.isTemplate = true
        cachedIcons[name] = image
        return image
    }

    // MARK: - Status Item Click Routing

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover(relativeTo: sender)
            return
        }

        let isRightClick = (event.type == .rightMouseUp)
        let isControlClick = event.modifierFlags.contains(.control)
        let isOptionClick = event.modifierFlags.contains(.option)

        if isRightClick || isControlClick {
            closePopover()
            refreshMenuItems()
            statusItem.menu = sharedMenu
            sender.performClick(nil)
            statusItem.menu = nil
            return
        }

        if isOptionClick {
            // `⌥`-click toggles lamp power without opening anything.
            store.togglePower()
            return
        }

        togglePopover(relativeTo: sender)
    }

    private func togglePopover(relativeTo button: NSStatusBarButton) {
        if popover.isShown {
            closePopover()
        } else {
            // If the mouse-down of this very click already dismissed the popover (resign-active,
            // Space change), the mouse-up action must not reopen it: the click is the "close" half
            // of the toggle.
            if ProcessInfo.processInfo.systemUptime - lastAutomaticDismissal < 0.5 {
                return
            }
            ensurePopoverContentLoaded()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            // Needed for Esc, Tab, and arrow keys, while clearing initial
            // auto-focus so mouse-click open shows no stray focus ring.
            activateApp()
            if let window = popover.contentViewController?.view.window {
                window.makeKey()
                window.makeFirstResponder(nil)
            }
            installDismissalMonitors()
            store.setPopoverOpen(true)
        }
    }

    private func closePopover(automatic: Bool = false) {
        guard popover.isShown else { return }
        if automatic {
            lastAutomaticDismissal = ProcessInfo.processInfo.systemUptime
        }
        popover.close()
    }

    /// A menu bar agent has to take activation itself: the cooperative `NSApp.activate()` is
    /// routinely not granted to an `LSUIElement` app, which leaves the popover in an inactive app.
    private func activateApp() {
        guard !NSApp.isActive else { return }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// A menu popped up while the app is inactive is cancelled as soon as the triggering click
    /// activates the app, so the first click appears to do nothing. Wait for activation first.
    private func popUpSharedMenu(from anchorView: NSView?) {
        guard !NSApp.isActive else {
            presentSharedMenu(from: anchorView)
            return
        }
        activateApp()
        Task { @MainActor [weak self, weak anchorView] in
            for _ in 0..<30 where !NSApp.isActive {
                try? await Task.sleep(for: .milliseconds(10))
            }
            // Leave the main dispatch queue before entering menu tracking, so main-actor work
            // (status updates) keeps running while the menu is open.
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated {
                    guard let self, self.popover.isShown else { return }
                    self.presentSharedMenu(from: anchorView)
                }
            }
        }
    }

    private func presentSharedMenu(from anchorView: NSView?) {
        refreshMenuItems()
        var itemSelected = false
        if let anchorView, anchorView.window != nil {
            let origin = NSPoint(x: 0, y: anchorView.isFlipped ? anchorView.bounds.height + 4 : -4)
            itemSelected = sharedMenu.popUp(positioning: nil, at: origin, in: anchorView)
        } else if let button = statusItem.button {
            itemSelected = sharedMenu.popUp(
                positioning: nil,
                at: NSPoint(x: 0, y: button.bounds.height + 4),
                in: button
            )
        }
        // Menu tracking swallows the click that dismisses it. If that click landed outside the
        // popover, treat it as an outside click for the popover too.
        if !itemSelected, popover.isShown, !isMouseOverPopover(), !isMouseOverStatusButton() {
            closePopover()
        }
    }

    private func isMouseOverPopover() -> Bool {
        guard let frame = popover.contentViewController?.view.window?.frame else { return false }
        return frame.contains(NSEvent.mouseLocation)
    }

    private func isMouseOverStatusButton() -> Bool {
        guard let frame = statusItem.button?.window?.frame else { return false }
        return frame.contains(NSEvent.mouseLocation)
    }

    // MARK: - Popover Dismissal

    private func installDismissalMonitors() {
        removeDismissalMonitors()

        // Clicks delivered to other apps, the desktop, or other status items. A click on our own
        // status button belongs to `handleStatusItemClick`; if the system also reports it here,
        // closing on mouse-down would make the mouse-up action reopen the popover.
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isMouseOverStatusButton() else { return }
                // Marked automatic as a second guard, in case the icon's frame is not available
                // in this process and the check above cannot recognise a click on it.
                self.closePopover(automatic: true)
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  event.keyCode == 53, // Esc
                  self.popover.isShown,
                  event.window === self.popover.contentViewController?.view.window
            else { return event }
            self.closePopover()
            return nil
        }

        let close: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closePopover(automatic: true)
            }
        }
        let appCenter = NotificationCenter.default
        dismissalObservers.append((
            appCenter,
            appCenter.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: .main,
                using: close
            )
        ))
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        dismissalObservers.append((
            workspaceCenter,
            workspaceCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main,
                using: close
            )
        ))
    }

    private func removeDismissalMonitors() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        for observer in dismissalObservers {
            observer.center.removeObserver(observer.token)
        }
        dismissalObservers.removeAll()
    }

    // MARK: - NSPopoverDelegate

    func popoverDidClose(_ notification: Notification) {
        removeDismissalMonitors()
        store.setPopoverOpen(false)
        // Release SwiftUI hosting tree and scroll monitors once closed and idle.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.popover.isShown else { return }
            self.popover.contentViewController = nil
        }
    }

    // MARK: - Menu Item Refresh & Actions

    private func refreshMenuItems() {
        powerMenuItem.title = store.isPowerOn
            ? L10n.string("menu.turn_off")
            : L10n.string("menu.turn_on")
        powerMenuItem.isEnabled = store.isConnected

        sleepSyncMenuItem.title = L10n.string("menu.sleep_sync")
        sleepSyncMenuItem.state = store.sleepSyncEnabled ? .on : .off
        sleepSyncMenuItem.isEnabled = true

        cameraSyncMenuItem.title = L10n.string("menu.camera_sync")
        cameraSyncMenuItem.state = store.cameraSyncEnabled ? .on : .off
        cameraSyncMenuItem.isEnabled = true

        configureLoginMenuItem()

        aboutMenuItem.title = L10n.string("menu.about")
        aboutMenuItem.isEnabled = true

        quitMenuItem.title = L10n.string("menu.quit")
        quitMenuItem.isEnabled = true
    }

    private func configureLoginMenuItem() {
        let status = SMAppService.mainApp.status
        let runningInApplications = Self.isRunningInApplicationsFolder()

        if status == .requiresApproval {
            loginMenuItem.title = L10n.string("menu.login_needs_approval")
            loginMenuItem.state = .off
            loginMenuItem.isEnabled = true
            loginMenuItem.toolTip = nil
            loginMenuItem.isHidden = false
        } else if runningInApplications || status == .enabled {
            // Registration is only offered when running from `/Applications`,
            // while still allowing unregister if already enabled.
            loginMenuItem.title = L10n.string("menu.open_at_login")
            loginMenuItem.state = (status == .enabled) ? .on : .off
            loginMenuItem.isEnabled = true
            loginMenuItem.toolTip = nil
            loginMenuItem.isHidden = false
        } else {
            loginMenuItem.title = L10n.string("menu.open_at_login")
            loginMenuItem.state = .off
            loginMenuItem.isEnabled = false
            loginMenuItem.toolTip = L10n.string("menu.login_requires_applications_tip")
            loginMenuItem.isHidden = false
        }
    }

    @objc private func handleMenuTogglePower() {
        store.togglePower()
    }

    @objc private func handleMenuToggleSleepSync() {
        store.sleepSyncEnabled.toggle()
    }

    @objc private func handleMenuToggleCameraSync() {
        store.cameraSyncEnabled.toggle()
    }

    @objc private func handleMenuLoginItem() {
        let service = SMAppService.mainApp
        switch service.status {
        case .requiresApproval:
            SMAppService.openSystemSettingsLoginItems()
        case .enabled:
            try? service.unregister()
        case .notRegistered, .notFound:
            guard Self.isRunningInApplicationsFolder() else { return }
            try? service.register()
            if service.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        @unknown default:
            break
        }
    }

    @objc private func handleMenuAbout() {
        closePopover()
        NSApp.activate()

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let disclaimer = NSAttributedString(
            string: L10n.string("about.disclaimer"),
            attributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph
            ]
        )

        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: disclaimer
        ])
    }

    @objc private func handleMenuQuit() {
        NSApp.terminate(nil)
    }

    static func isRunningInApplicationsFolder(bundleURL: URL = Bundle.main.bundleURL) -> Bool {
        let resolvedPath = bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        return resolvedPath.hasPrefix("/Applications/")
    }
}
