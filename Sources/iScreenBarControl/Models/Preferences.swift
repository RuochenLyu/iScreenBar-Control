import Foundation

/// Persisted snapshot recorded *before* display-sleep suppression commands are sent.
public struct SuppressionRecord: Codable, Sendable, Equatable {
    public var radarWasOn: Bool
    public var lampWasOn: Bool

    public init(radarWasOn: Bool, lampWasOn: Bool) {
        self.radarWasOn = radarWasOn
        self.lampWasOn = lampWasOn
    }
}

/// Abstraction over persisted automation settings and crash-safe suppression state.
@MainActor
public protocol PreferencesManaging: AnyObject {
    var sleepSyncEnabled: Bool { get set }
    var cameraSyncEnabled: Bool { get set }
    var presenceAwayTimeout: PresenceAwayTimeout { get set }
    var presenceSensitivity: PresenceSensitivity { get set }
    var suppressionRecord: SuppressionRecord? { get set }
}

/// Production `UserDefaults`-backed preferences.
@MainActor
public final class UserDefaultsPreferences: PreferencesManaging {
    private enum Keys {
        static let sleepSyncEnabled = "sleepSyncEnabled"
        static let cameraSyncEnabled = "cameraSyncEnabled"
        static let presenceAwayMinutes = "presence.awayMinutes"
        static let presenceSensitivity = "presence.sensitivity"
        static let suppressionExists = "suppression.exists"
        static let suppressionRadarWasOn = "suppression.radarWasOn"
        static let suppressionLampWasOn = "suppression.lampWasOn"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Keys.sleepSyncEnabled: true,
            Keys.cameraSyncEnabled: true,
            Keys.presenceAwayMinutes: PresenceAwayTimeout.default.rawValue,
            Keys.presenceSensitivity: PresenceSensitivity.default.rawValue
        ])
    }

    public var sleepSyncEnabled: Bool {
        get { defaults.bool(forKey: Keys.sleepSyncEnabled) }
        set { defaults.set(newValue, forKey: Keys.sleepSyncEnabled) }
    }

    public var cameraSyncEnabled: Bool {
        get { defaults.bool(forKey: Keys.cameraSyncEnabled) }
        set { defaults.set(newValue, forKey: Keys.cameraSyncEnabled) }
    }

    public var presenceAwayTimeout: PresenceAwayTimeout {
        get { PresenceAwayTimeout(rawValue: defaults.integer(forKey: Keys.presenceAwayMinutes)) ?? .default }
        set { defaults.set(newValue.rawValue, forKey: Keys.presenceAwayMinutes) }
    }

    public var presenceSensitivity: PresenceSensitivity {
        get { PresenceSensitivity(rawValue: defaults.integer(forKey: Keys.presenceSensitivity)) ?? .default }
        set { defaults.set(newValue.rawValue, forKey: Keys.presenceSensitivity) }
    }

    public var suppressionRecord: SuppressionRecord? {
        get {
            guard defaults.bool(forKey: Keys.suppressionExists) else {
                return nil
            }
            return SuppressionRecord(
                radarWasOn: defaults.bool(forKey: Keys.suppressionRadarWasOn),
                lampWasOn: defaults.bool(forKey: Keys.suppressionLampWasOn)
            )
        }
        set {
            if let record = newValue {
                defaults.set(record.radarWasOn, forKey: Keys.suppressionRadarWasOn)
                defaults.set(record.lampWasOn, forKey: Keys.suppressionLampWasOn)
                defaults.set(true, forKey: Keys.suppressionExists)
            } else {
                defaults.set(false, forKey: Keys.suppressionExists)
                defaults.removeObject(forKey: Keys.suppressionRadarWasOn)
                defaults.removeObject(forKey: Keys.suppressionLampWasOn)
            }
        }
    }
}
