import Foundation

/// Whitelisted host-to-device commands permitted on output report `0x01`.
/// Never add report `0x21` or unlisted command bytes.
public enum ScreenBarCommand: Sendable, Equatable {
    case enterAutoDimming
    case setColorTemperature(Int)
    case setBrightness(Int)
    /// `tuning` is only transmitted together with "on"; "off" is always the single byte `00`.
    case setPresence(Bool, tuning: PresenceTuning? = nil)
    case setPower(Bool)
    case setVideoMode(Bool)
    case queryStatus

    /// Underlying protocol command byte used for framing, coalescing, and ACK matching.
    public var commandByte: UInt8 {
        switch self {
        case .enterAutoDimming: return 0x01
        case .setColorTemperature: return 0x03
        case .setBrightness: return 0x04
        case .setPresence: return 0x06
        case .setPower: return 0x07
        case .setVideoMode: return 0x09
        case .queryStatus: return 0x20
        }
    }
}

/// Decoded device-to-host frame received on input report `0x02`.
public enum ScreenBarInputFrame: Sendable, Equatable {
    case acknowledgement(commandEcho: UInt8, succeeded: Bool)
    case status(LightState)

    public var commandEcho: UInt8 {
        switch self {
        case let .acknowledgement(cmd, _): return cmd
        case .status: return ScreenBarCommand.queryStatus.commandByte
        }
    }

    public var succeeded: Bool {
        switch self {
        case let .acknowledgement(_, ok): return ok
        case .status: return true
        }
    }
}

/// Pure, hardware-free USB HID frame encoder and decoder for the iScreenBar.
public enum ScreenBarProtocol {
    public static let vendorID: Int = 0x04A5
    public static let productID: Int = 0x2501
    public static let usagePage: Int = 0x00FF
    public static let usage: Int = 0x01

    public static let outputReportID: UInt8 = 0x01
    public static let inputReportID: UInt8 = 0x02
    public static let reportByteCount: Int = 33

    public static let outputHeaderByte: UInt8 = 0xF0
    public static let inputHeaderByte: UInt8 = 0xE1

    public static let brightnessRange: ClosedRange<Int> = 1...100
    public static let colorTemperatureRange: ClosedRange<Int> = 2700...6500

    /// Encodes a whitelisted command into a 33-byte output report (`0x01` + 32-byte payload).
    public static func encode(_ command: ScreenBarCommand) -> [UInt8] {
        let payload = encodePayload(for: command)
        let cmd = command.commandByte
        let length = UInt8(payload.count + 4)
        let checksum = payload.reduce(outputHeaderByte &+ cmd &+ length, &+)

        var bytes = [UInt8](repeating: 0x00, count: reportByteCount)
        bytes[0] = outputReportID
        bytes[1] = outputHeaderByte
        bytes[2] = cmd
        bytes[3] = length
        bytes[4] = checksum
        for (offset, byte) in payload.enumerated() {
            bytes[5 + offset] = byte
        }
        return bytes
    }

    /// Decodes a 33-byte input report (`0x02 E1 ...`).
    /// Returns `nil` for other report IDs (e.g. `0x22`), malformed lengths, bad checksums, or brightness > 100.
    public static func decode(_ bytes: [UInt8]) -> ScreenBarInputFrame? {
        guard bytes.count == reportByteCount,
              bytes[0] == inputReportID,
              bytes[1] == inputHeaderByte
        else {
            return nil
        }

        let cmdEcho = bytes[2]
        let frameLength = Int(bytes[3])
        // Minimum valid input frame includes E1, cmdEcho, len, checksum, and result (len >= 5).
        guard frameLength >= 5, 1 + frameLength <= reportByteCount else {
            return nil
        }

        let expectedChecksum = bytes[5..<(1 + frameLength)].reduce(
            bytes[1] &+ bytes[2] &+ bytes[3],
            &+
        )
        guard bytes[4] == expectedChecksum else {
            return nil
        }

        let succeeded = (bytes[5] == 0x01)

        if cmdEcho == ScreenBarCommand.queryStatus.commandByte, succeeded {
            // Status reply requires bytes up to index [10] (or [13] on real hardware where len == 0x0D).
            guard 1 + frameLength >= 11 else {
                return nil
            }
            let centerBrightness = Int(bytes[10])
            guard centerBrightness <= 100 else {
                return nil
            }

            let flags = bytes[6]
            let isVideo = (flags & 0x80) != 0
            let brightness: Int
            if 1 + frameLength >= 14 {
                let sideBrightness = Int(bytes[13])
                guard sideBrightness <= 100 else {
                    return nil
                }
                brightness = isVideo ? sideBrightness : centerBrightness
            } else {
                brightness = centerBrightness
            }

            let colorTemp = Int((UInt16(bytes[8]) << 8) | UInt16(bytes[9]))
            let state = decodeStatusFlags(
                flags,
                brightness: brightness,
                colorTemperature: colorTemp
            )
            return .status(state)
        }

        return .acknowledgement(commandEcho: cmdEcho, succeeded: succeeded)
    }

    /// Decodes byte `[6]` status bitmasks.
    public static func decodeStatusFlags(
        _ flags: UInt8,
        brightness: Int,
        colorTemperature: Int
    ) -> LightState {
        LightState(
            isPowerOn: (flags & 0x01) != 0,
            isAutoDimming: (flags & 0x06) == 0x04,
            isPresenceEnabled: (flags & 0x60) == 0x20,
            isVideoMode: (flags & 0x80) != 0,
            brightness: brightness,
            colorTemperature: colorTemperature,
            rawFlags: flags
        )
    }

    /// Formats a byte buffer as uppercase space-separated hex for diagnostic logging.
    public static func hexString(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    private static func encodePayload(for command: ScreenBarCommand) -> [UInt8] {
        switch command {
        case .enterAutoDimming, .queryStatus:
            return []
        case let .setColorTemperature(kelvin):
            let clamped = UInt16(kelvin.clamped(to: colorTemperatureRange))
            let hi = UInt8((clamped >> 8) & 0xFF)
            let lo = UInt8(clamped & 0xFF)
            return [hi, lo, hi, lo]
        case let .setBrightness(percent):
            let clamped = UInt8(percent.clamped(to: brightnessRange))
            return [clamped, clamped]
        case let .setPresence(enabled, tuning):
            guard enabled else { return [0x00] }
            guard let tuning else { return [0x01] }
            // Payload layout adapted from iScreenBar-StudioDisplay-Sync (MIT),
            // Copyright (c) 2026 rogerbush007-a11y: [on, away minutes, sensitivity 0...2].
            return [0x01, UInt8(tuning.awayTimeout.minutes), UInt8(tuning.sensitivity.rawValue)]
        case let .setPower(on):
            return [on ? 0x01 : 0x00]
        case let .setVideoMode(enabled):
            return [enabled ? 0x01 : 0x00]
        }
    }
}
