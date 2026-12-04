import Foundation

/// How long the lamp waits after the radar stops seeing anyone before it turns off.
/// The raw value is the minute count sent in the `0x06` payload.
public enum PresenceAwayTimeout: Int, CaseIterable, Sendable, Identifiable {
    case threeMinutes = 3
    case fiveMinutes = 5
    case tenMinutes = 10

    public static let `default`: PresenceAwayTimeout = .threeMinutes

    public var id: Int { rawValue }
    public var minutes: Int { rawValue }
}

/// Radar detection sensitivity. The raw value is the level sent in the `0x06` payload.
public enum PresenceSensitivity: Int, CaseIterable, Sendable, Identifiable {
    case low = 0
    case medium = 1
    case high = 2

    public static let `default`: PresenceSensitivity = .high

    public var id: Int { rawValue }
}

/// Parameters that accompany "Presence on". The lamp does not report them back, so the app is
/// their source of truth (DESIGN.md §7).
public struct PresenceTuning: Sendable, Equatable {
    public var awayTimeout: PresenceAwayTimeout
    public var sensitivity: PresenceSensitivity

    public init(
        awayTimeout: PresenceAwayTimeout = .default,
        sensitivity: PresenceSensitivity = .default
    ) {
        self.awayTimeout = awayTimeout
        self.sensitivity = sensitivity
    }
}
