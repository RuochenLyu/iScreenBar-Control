import AppKit
import Foundation

@MainActor
public protocol OfficialAppMonitoring: AnyObject {
    var isOfficialAppRunning: Bool { get }
    func start(onChange: @escaping @MainActor (Bool) -> Void)
    func stop()
}

/// Detects whether the official vendor app (`com.benq.cr26`) is running so the popover
/// can surface a non-blocking conflict banner.
@MainActor
public final class OfficialAppMonitor: OfficialAppMonitoring {
    public nonisolated static let targetBundleIdentifier = "com.benq.cr26"

    public private(set) var isOfficialAppRunning: Bool = false

    private var observers: [NSObjectProtocol] = []
    private var onChange: (@MainActor (Bool) -> Void)?

    public init() {
        self.isOfficialAppRunning = Self.checkRunning()
    }

    public func start(onChange: @escaping @MainActor (Bool) -> Void) {
        stop()
        self.onChange = onChange
        let initial = Self.checkRunning()
        self.isOfficialAppRunning = initial
        onChange(initial)

        let center = NSWorkspace.shared.notificationCenter

        observers.append(
            center.addObserver(
                forName: NSWorkspace.didLaunchApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let bundleID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                guard bundleID == Self.targetBundleIdentifier else { return }
                MainActor.assumeIsolated {
                    self?.refreshState()
                }
            }
        )

        observers.append(
            center.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let bundleID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                guard bundleID == Self.targetBundleIdentifier else { return }
                MainActor.assumeIsolated {
                    self?.refreshState()
                }
            }
        )
    }

    public func stop() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in observers {
            center.removeObserver(observer)
        }
        observers.removeAll()
        onChange = nil
    }

    private func refreshState() {
        let running = Self.checkRunning()
        guard running != isOfficialAppRunning else { return }
        isOfficialAppRunning = running
        onChange?(running)
    }

    private static func checkRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == targetBundleIdentifier
        }
    }
}
