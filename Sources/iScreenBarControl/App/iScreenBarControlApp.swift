import AppKit

@main
@MainActor
final class IScreenBarControlApp: NSObject, NSApplicationDelegate {
    private var store: LightStore?
    private var statusBarController: StatusBarController?

    static func main() {
        let app = NSApplication.shared
        let delegate = IScreenBarControlApp()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installMinimalKeyMenu()
        // Do not open real HID hardware or status bar UI when hosted by XCTest.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return
        }
        let lightStore = LightStore()
        self.store = lightStore
        self.statusBarController = StatusBarController(store: lightStore)
        lightStore.start()
    }

    /// Provides standard `⌘Q` (Quit) and `⌘W` (Close) key equivalents while the popover or About panel
    /// is key, without displaying an application menu bar (`LSUIElement`).
    private func installMinimalKeyMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)

        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: "Close",
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        appMenu.addItem(
            withTitle: "Quit",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        NSApp.mainMenu = mainMenu
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard let store else { return }
        // Restore presence and clear suppression record if quitting while suppressed.
        let semaphore = DispatchSemaphore(value: 0)
        Task { @MainActor in
            await store.prepareForTermination()
            await store.stop()
            semaphore.signal()
        }
        // Pump brief run-loop slice so MainActor Task + HID queue flush before process exit.
        let deadline = Date(timeIntervalSinceNow: 0.4)
        while semaphore.wait(timeout: .now()) == .timedOut, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
    }
}
