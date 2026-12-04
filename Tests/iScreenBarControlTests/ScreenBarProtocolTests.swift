import XCTest
@testable import iScreenBarControl

final class ScreenBarProtocolTests: XCTestCase {
    // MARK: - Output Frame Encoding

    func testEncodeEnterAutoDimming() {
        let frame = ScreenBarProtocol.encode(.enterAutoDimming)
        XCTAssertEqual(frame.count, 33)
        // checksum = (0xF0 + 0x01 + 0x04) & 0xFF = 0xF5
        XCTAssertEqual(Array(frame.prefix(6)), [0x01, 0xF0, 0x01, 0x04, 0xF5, 0x00])
        XCTAssertTrue(frame.dropFirst(5).allSatisfy { $0 == 0x00 })
    }

    func testEncodeQueryStatus() {
        let frame = ScreenBarProtocol.encode(.queryStatus)
        XCTAssertEqual(frame.count, 33)
        // checksum = (0xF0 + 0x20 + 0x04) & 0xFF = 0x14
        XCTAssertEqual(Array(frame.prefix(6)), [0x01, 0xF0, 0x20, 0x04, 0x14, 0x00])
        XCTAssertTrue(frame.dropFirst(5).allSatisfy { $0 == 0x00 })
    }

    func testEncodeSetColorTemperatureBigEndianWrittenTwice() {
        // 4500K = 0x1194 -> payload [0x11, 0x94, 0x11, 0x94], len = 8
        // checksum = (0xF0 + 0x03 + 0x08 + 0x11 + 0x94 + 0x11 + 0x94) & 0xFF = 0x45
        let frame = ScreenBarProtocol.encode(.setColorTemperature(4500))
        XCTAssertEqual(frame.count, 33)
        XCTAssertEqual(
            Array(frame.prefix(10)),
            [0x01, 0xF0, 0x03, 0x08, 0x45, 0x11, 0x94, 0x11, 0x94, 0x00]
        )
        XCTAssertTrue(frame.dropFirst(9).allSatisfy { $0 == 0x00 })
    }

    func testEncodeSetColorTemperatureClampsBounds() {
        let low = ScreenBarProtocol.encode(.setColorTemperature(1500))
        // 2700K = 0x0A8C
        XCTAssertEqual(Array(low[5...8]), [0x0A, 0x8C, 0x0A, 0x8C])

        let high = ScreenBarProtocol.encode(.setColorTemperature(9000))
        // 6500K = 0x1964
        XCTAssertEqual(Array(high[5...8]), [0x19, 0x64, 0x19, 0x64])
    }

    func testEncodeSetBrightnessWrittenTwiceAndClamped() {
        // 65% = 0x41 -> payload [0x41, 0x41], len = 6
        // checksum = (0xF0 + 0x04 + 0x06 + 0x41 + 0x41) & 0xFF = 0x7C
        let frame = ScreenBarProtocol.encode(.setBrightness(65))
        XCTAssertEqual(Array(frame.prefix(8)), [0x01, 0xF0, 0x04, 0x06, 0x7C, 0x41, 0x41, 0x00])

        let low = ScreenBarProtocol.encode(.setBrightness(0))
        XCTAssertEqual(Array(low[5...6]), [0x01, 0x01])

        let high = ScreenBarProtocol.encode(.setBrightness(150))
        XCTAssertEqual(Array(high[5...6]), [0x64, 0x64])
    }

    func testEncodeBooleanCommands() {
        let powerOn = ScreenBarProtocol.encode(.setPower(true))
        // (0xF0 + 0x07 + 0x05 + 0x01) & 0xFF = 0xFD
        XCTAssertEqual(Array(powerOn.prefix(6)), [0x01, 0xF0, 0x07, 0x05, 0xFD, 0x01])

        let powerOff = ScreenBarProtocol.encode(.setPower(false))
        XCTAssertEqual(Array(powerOff.prefix(6)), [0x01, 0xF0, 0x07, 0x05, 0xFC, 0x00])

        let presenceOn = ScreenBarProtocol.encode(.setPresence(true))
        // (0xF0 + 0x06 + 0x05 + 0x01) & 0xFF = 0xFC
        XCTAssertEqual(Array(presenceOn.prefix(6)), [0x01, 0xF0, 0x06, 0x05, 0xFC, 0x01])

        // Tuned "on": payload [01, minutes, sensitivity], len 0x07.
        // (0xF0 + 0x06 + 0x07 + 0x01 + 0x05 + 0x01) & 0xFF = 0x04
        let tunedOn = ScreenBarProtocol.encode(
            .setPresence(true, tuning: PresenceTuning(awayTimeout: .fiveMinutes, sensitivity: .medium))
        )
        XCTAssertEqual(Array(tunedOn.prefix(9)), [0x01, 0xF0, 0x06, 0x07, 0x04, 0x01, 0x05, 0x01, 0x00])

        let defaultTunedOn = ScreenBarProtocol.encode(.setPresence(true, tuning: PresenceTuning()))
        XCTAssertEqual(Array(defaultTunedOn.prefix(8)), [0x01, 0xF0, 0x06, 0x07, 0x03, 0x01, 0x03, 0x02])

        // "Off" never carries tuning bytes.
        let tunedOff = ScreenBarProtocol.encode(.setPresence(false, tuning: PresenceTuning()))
        XCTAssertEqual(Array(tunedOff.prefix(7)), [0x01, 0xF0, 0x06, 0x05, 0xFB, 0x00, 0x00])

        let videoOff = ScreenBarProtocol.encode(.setVideoMode(false))
        // (0xF0 + 0x09 + 0x05 + 0x00) & 0xFF = 0xFE
        XCTAssertEqual(Array(videoOff.prefix(6)), [0x01, 0xF0, 0x09, 0x05, 0xFE, 0x00])
    }

    // MARK: - Input Frame & Status Decoding

    func testDecodeAcknowledgementSuccessAndFailure() {
        let okFrame = makeInputFrame(cmdEcho: 0x07, result: 0x01, payload: [])
        XCTAssertEqual(
            ScreenBarProtocol.decode(okFrame),
            .acknowledgement(commandEcho: 0x07, succeeded: true)
        )

        let failFrame = makeInputFrame(cmdEcho: 0x04, result: 0x00, payload: [])
        XCTAssertEqual(
            ScreenBarProtocol.decode(failFrame),
            .acknowledgement(commandEcho: 0x04, succeeded: false)
        )
    }

    func testDecodeStatusReplyAndBitmasks() {
        // Flags: power (0x01) | autoDimming (0x04) | presence (0x20) | videoMode (0x80) = 0xA5
        // CCT = 4500K (0x11, 0x94), Brightness = 65 (0x41)
        // Payload starting at [6]: [flags, reserved, cctHi, cctLo, brightness]
        let frame = makeInputFrame(
            cmdEcho: 0x20,
            result: 0x01,
            payload: [0xA5, 0x00, 0x11, 0x94, 0x41]
        )

        let decoded = ScreenBarProtocol.decode(frame)
        XCTAssertEqual(
            decoded,
            .status(
                LightState(
                    isPowerOn: true,
                    isAutoDimming: true,
                    isPresenceEnabled: true,
                    isVideoMode: true,
                    brightness: 65,
                    colorTemperature: 4500,
                    rawFlags: 0xA5
                )
            )
        )
    }

    func testDecodeReal13ByteStatusReplyUsesSideZoneBrightnessInVideoMode() {
        // Real hardware frame measured on 0x04A5:0x2501 when Video Mode is ON after setBrightness(55):
        // 02 E1 20 0D 4B 01 89 88 12 5C 18 12 5C 37 00...
        // Center zone [10] = 0x18 (24%), Side zone [13] = 0x37 (55%), CCT = 0x125C (4700K), flags = 0x89
        var raw = [UInt8](repeating: 0x00, count: 33)
        let prefix: [UInt8] = [0x02, 0xE1, 0x20, 0x0D, 0x4B, 0x01, 0x89, 0x88, 0x12, 0x5C, 0x18, 0x12, 0x5C, 0x37]
        for (i, b) in prefix.enumerated() { raw[i] = b }

        XCTAssertEqual(
            ScreenBarProtocol.decode(raw),
            .status(
                LightState(
                    isPowerOn: true,
                    isAutoDimming: false,
                    isPresenceEnabled: false,
                    isVideoMode: true,
                    brightness: 55,
                    colorTemperature: 4700,
                    rawFlags: 0x89
                )
            )
        )
    }

    func testStatusFlagMasksRejectUnknownInterferingBits() {
        // Bit 1 (0x02) and bit 6 (0x40) have unknown meaning and must not masquerade as Auto Dimming or Presence.
        let noisyOff = ScreenBarProtocol.decodeStatusFlags(
            0x02 | 0x40,
            brightness: 50,
            colorTemperature: 4000
        )
        XCTAssertFalse(noisyOff.isPowerOn)
        XCTAssertFalse(noisyOff.isAutoDimming, "(0x42 & 0x06) == 0x02 != 0x04")
        XCTAssertFalse(noisyOff.isPresenceEnabled, "(0x42 & 0x60) == 0x40 != 0x20")
        XCTAssertFalse(noisyOff.isVideoMode)

        // When bit 1 is also set alongside bit 2 (0x06), mask check `(b & 0x06) == 0x04` must be false.
        let bothAutoBits = ScreenBarProtocol.decodeStatusFlags(
            0x06,
            brightness: 50,
            colorTemperature: 4000
        )
        XCTAssertFalse(bothAutoBits.isAutoDimming)

        // When bit 6 is also set alongside bit 5 (0x60), mask check `(b & 0x60) == 0x20` must be false.
        let bothPresenceBits = ScreenBarProtocol.decodeStatusFlags(
            0x60,
            brightness: 50,
            colorTemperature: 4000
        )
        XCTAssertFalse(bothPresenceBits.isPresenceEnabled)

        // Unrelated bits 3 and 4 (0x08 | 0x10) must not disturb valid Auto Dimming (0x04) or Presence (0x20).
        let withUnrelatedBits = ScreenBarProtocol.decodeStatusFlags(
            0x01 | 0x04 | 0x08 | 0x10 | 0x20,
            brightness: 80,
            colorTemperature: 5700
        )
        XCTAssertTrue(withUnrelatedBits.isPowerOn)
        XCTAssertTrue(withUnrelatedBits.isAutoDimming)
        XCTAssertTrue(withUnrelatedBits.isPresenceEnabled)
        XCTAssertFalse(withUnrelatedBits.isVideoMode)
    }

    func testDecodeDiscardsInvalidFrames() {
        // Wrong report ID (0x22 must be ignored)
        var wrongReportID = makeInputFrame(cmdEcho: 0x07, result: 0x01, payload: [])
        wrongReportID[0] = 0x22
        XCTAssertNil(ScreenBarProtocol.decode(wrongReportID))

        // Bad checksum
        var badChecksum = makeInputFrame(
            cmdEcho: 0x20,
            result: 0x01,
            payload: [0x01, 0x00, 0x11, 0x94, 0x41]
        )
        badChecksum[4] &+= 1
        XCTAssertNil(ScreenBarProtocol.decode(badChecksum))

        // Brightness above 100 must be discarded
        let overBrightness = makeInputFrame(
            cmdEcho: 0x20,
            result: 0x01,
            payload: [0x01, 0x00, 0x11, 0x94, 101]
        )
        XCTAssertNil(ScreenBarProtocol.decode(overBrightness))

        // Wrong buffer size
        XCTAssertNil(ScreenBarProtocol.decode([0x02, 0xE1, 0x07, 0x05, 0xEF, 0x01]))
    }

    func testPresetsFollowSpecOrderAndValues() {
        let presets = LightPreset.allCases
        XCTAssertEqual(presets, [.focus, .daily, .reading, .night])
        XCTAssertEqual(presets.map(\.brightness), [100, 70, 85, 20])
        XCTAssertEqual(presets.map(\.colorTemperature), [4000, 2700, 3300, 2700])
    }

    // MARK: - Helpers

    private func makeInputFrame(
        cmdEcho: UInt8,
        result: UInt8,
        payload: [UInt8]
    ) -> [UInt8] {
        var bytes = [UInt8](repeating: 0x00, count: 33)
        let len = UInt8(payload.count + 5)
        var sum = UInt8(0xE1) &+ cmdEcho &+ len &+ result
        for b in payload {
            sum &+= b
        }
        bytes[0] = 0x02
        bytes[1] = 0xE1
        bytes[2] = cmdEcho
        bytes[3] = len
        bytes[4] = sum
        bytes[5] = result
        for (idx, b) in payload.enumerated() {
            bytes[6 + idx] = b
        }
        return bytes
    }
}
