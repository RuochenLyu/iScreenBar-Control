import AppKit
import CoreGraphics
import Foundation

/// Events emitted by `DisplaySleepMonitor`.
public enum PowerSleepEvent: Sendable, Equatable {
    case screensDidSleep
    case screensDidWake
    case systemWillSleep
    case systemDidWake
}

@MainActor
public protocol DisplaySleepMonitoring: AnyObject {
    var isDisplayAsleep: Bool { get }
    func start(handler: @escaping @MainActor (PowerSleepEvent) -> Void)
    func stop()
}

/// Observes display sleep/wake and system sleep/wake notifications.
/// Never observes screen lock, and never checks display vendor or model IDs.
@MainActor
public final class DisplaySleepMonitor: DisplaySleepMonitoring {
    public private(set) var isDisplayAsleep: Bool

    private var observers: [NSObjectProtocol] = []
    private var handler: (@MainActor (PowerSleepEvent) -> Void)?

    public init() {
        self.isDisplayAsleep = Self.queryHardwareDisplaysAsleep()
    }

    public func start(handler: @escaping @MainActor (PowerSleepEvent) -> Void) {
        stop()
        self.handler = handler
        self.isDisplayAsleep = Self.queryHardwareDisplaysAsleep()

        let center = NSWorkspace.shared.notificationCenter

        observers.append(
            center.addObserver(
                forName: NSWorkspace.screensDidSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isDisplayAsleep = true
                    self.handler?(.screensDidSleep)
                }
            }
        )

        observers.append(
            center.addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isDisplayAsleep = false
                    self.handler?(.screensDidWake)
                }
            }
        )

        observers.append(
            center.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isDisplayAsleep = true
                    self.handler?(.systemWillSleep)
                }
            }
        )

        observers.append(
            center.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // Never clear `isDisplayAsleep` here: during Power Nap / DarkWake,
                    // `didWakeNotification` fires while the display remains dark.
                    self.handler?(.systemDidWake)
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
        handler = nil
    }

    private static func queryHardwareDisplaysAsleep() -> Bool {
        var displayCount: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &displayCount) == .success, displayCount > 0 else {
            return CGDisplayIsAsleep(CGMainDisplayID()) != 0
        }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        guard CGGetOnlineDisplayList(displayCount, &displays, &displayCount) == .success, displayCount > 0 else {
            return CGDisplayIsAsleep(CGMainDisplayID()) != 0
        }
        let activeSlice = displays.prefix(Int(displayCount))
        return activeSlice.allSatisfy { CGDisplayIsAsleep($0) != 0 }
    }
}
