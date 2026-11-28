import Foundation

/// Decoded hardware status reported by the iScreenBar in response to command `0x20`.
public struct LightState: Sendable, Equatable {
    public var isPowerOn: Bool
    public var isAutoDimming: Bool
    public var isPresenceEnabled: Bool
    public var isVideoMode: Bool
    /// Raw brightness percentage reported by hardware (`0...100`).
    public var brightness: Int
    /// Raw color temperature in Kelvin reported by hardware (e.g. `2700...6500`).
    public var colorTemperature: Int
    /// Raw byte `[6]` status bitfield for diagnostics and hardware verification.
    public var rawFlags: UInt8

    public init(
        isPowerOn: Bool,
        isAutoDimming: Bool,
        isPresenceEnabled: Bool,
        isVideoMode: Bool,
        brightness: Int,
        colorTemperature: Int,
        rawFlags: UInt8 = 0
    ) {
        self.isPowerOn = isPowerOn
        self.isAutoDimming = isAutoDimming
        self.isPresenceEnabled = isPresenceEnabled
        self.isVideoMode = isVideoMode
        self.brightness = brightness
        self.colorTemperature = colorTemperature
        self.rawFlags = rawFlags
    }
}

/// Fixed warm-biased lighting presets in display order.
public enum LightPreset: String, CaseIterable, Identifiable, Sendable {
    case focus
    case daily
    case reading
    case night

    public var id: String { rawValue }

    public var brightness: Int {
        switch self {
        case .focus: return 100
        case .daily: return 70
        case .reading: return 85
        case .night: return 20
        }
    }

    public var colorTemperature: Int {
        switch self {
        case .focus: return 4000
        case .daily: return 2700
        case .reading: return 3300
        case .night: return 2700
        }
    }

    public var localizationKey: String {
        switch self {
        case .focus: return "preset.focus"
        case .daily: return "preset.daily"
        case .reading: return "preset.reading"
        case .night: return "preset.night"
        }
    }
}

extension Comparable {
    func clamped(to limits: ClosedRange<Self>) -> Self {
        min(max(self, limits.lowerBound), limits.upperBound)
    }
}

extension Duration {
    var clampedNanoseconds: Int {
        let (seconds, attoseconds) = components
        let nsFromSeconds = seconds.multipliedReportingOverflow(by: 1_000_000_000)
        if nsFromSeconds.overflow { return Int.max }
        let nsFromAtto = attoseconds / 1_000_000_000
        let total = nsFromSeconds.partialValue.addingReportingOverflow(nsFromAtto)
        return total.overflow ? Int.max : max(0, Int(total.partialValue))
    }
}
