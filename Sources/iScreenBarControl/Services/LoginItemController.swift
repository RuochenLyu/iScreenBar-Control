import Foundation
import Observation
import ServiceManagement

/// Observable wrapper around `SMAppService.mainApp` for the "Open at Login" setting.
@MainActor
@Observable
final class LoginItemController {
    enum State: Equatable {
        case disabled
        case enabled
        /// Registered, but the user has to allow it in System Settings › Login Items.
        case requiresApproval
        /// Not registered and not running from `/Applications`, so registration is not offered.
        case unavailable
    }

    private(set) var state: State

    init() {
        self.state = Self.currentState()
    }

    /// `SMAppService` has no change notification; call this whenever the setting becomes visible.
    func refresh() {
        let next = Self.currentState()
        if state != next {
            state = next
        }
    }

    func setEnabled(_ enabled: Bool) {
        let service = SMAppService.mainApp
        if enabled {
            guard Self.isRunningInApplicationsFolder() else { return }
            try? service.register()
            if service.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        } else {
            try? service.unregister()
        }
        refresh()
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private static func currentState() -> State {
        switch SMAppService.mainApp.status {
        case .requiresApproval:
            return .requiresApproval
        case .enabled:
            // Unregistering stays possible wherever the app runs from.
            return .enabled
        default:
            return isRunningInApplicationsFolder() ? .disabled : .unavailable
        }
    }

    static func isRunningInApplicationsFolder(bundleURL: URL = Bundle.main.bundleURL) -> Bool {
        let resolvedPath = bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        return resolvedPath.hasPrefix("/Applications/")
    }
}
