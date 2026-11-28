import Dispatch
import Foundation
import IOKit
import XCTest
@testable import iScreenBarControl

private final class MockHIDBackend: HIDTransportBackend, @unchecked Sendable {
    var queue: DispatchSerialQueue?
    var onMatched: (@Sendable () -> Void)?
    var onRemoved: (@Sendable () -> Void)?
    var onInputReport: (@Sendable (UInt32, [UInt8]) -> Void)?

    var writtenReports: [(instant: ContinuousClock.Instant, bytes: [UInt8])] = []
    var autoAcknowledge: Bool = true
    var nextWriteStatus: IOReturn = kIOReturnSuccess

    func start(
        onQueue queue: DispatchSerialQueue,
        onMatched: @escaping @Sendable () -> Void,
        onRemoved: @escaping @Sendable () -> Void,
        onInputReport: @escaping @Sendable (UInt32, [UInt8]) -> Void
    ) {
        self.queue = queue
        self.onMatched = onMatched
        self.onRemoved = onRemoved
        self.onInputReport = onInputReport
    }

    func stop() {
        onMatched = nil
        onRemoved = nil
        onInputReport = nil
    }

    func invalidateCurrentDevice() {
        onRemoved?()
    }

    func writeOutputReport(_ bytes: [UInt8]) -> IOReturn {
        guard nextWriteStatus == kIOReturnSuccess else {
            let status = nextWriteStatus
            nextWriteStatus = kIOReturnSuccess
            return status
        }
        writtenReports.append((ContinuousClock.now, bytes))

        if autoAcknowledge, let q = queue {
            let cmd = bytes[2]
            let reply = Self.makeReply(for: cmd)
            q.asyncAfter(deadline: .now() + .milliseconds(5)) { [weak self] in
                self?.onInputReport?(0x02, reply)
            }
        }
        return kIOReturnSuccess
    }

    func simulateMatch() {
        queue?.async { [weak self] in
            self?.onMatched?()
        }
    }

    static func makeReply(for cmd: UInt8) -> [UInt8] {
        var out = [UInt8](repeating: 0x00, count: 33)
        out[0] = 0x02
        out[1] = 0xE1
        out[2] = cmd
        if cmd == 0x20 {
            let payload: [UInt8] = [0x21, 0x00, 0x11, 0x94, 0x41]
            let len = UInt8(payload.count + 5)
            out[3] = len
            out[5] = 0x01
            var sum = UInt8(0xE1) &+ cmd &+ len &+ 0x01
            for (idx, b) in payload.enumerated() {
                out[6 + idx] = b
                sum &+= b
            }
            out[4] = sum
        } else {
            out[3] = 0x05
            out[5] = 0x01
            out[4] = UInt8(0xE1) &+ cmd &+ 0x05 &+ 0x01
        }
        return out
    }
}

private final class StatusEventCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func record(_ event: ScreenBarHIDEvent) {
        guard case .statusReceived = event else { return }
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

final class ScreenBarHIDClientTests: XCTestCase {
    /// A command the lamp acknowledges but does not apply leaves the hardware state unchanged.
    /// The poll after the pending window must still reach the store, even when the poll interval
    /// is as long as the forwarding window itself.
    func testUnchangedStatusIsForwardedForOnePollPastTheWindowThenStops() async {
        let mock = MockHIDBackend()
        let counter = StatusEventCounter()
        let client = ScreenBarHIDClient(
            backend: mock,
            timing: .init(
                ackTimeout: .milliseconds(80),
                minimumCommandSpacing: .milliseconds(20),
                statusForwardingWindow: .milliseconds(50)
            )
        )

        await client.start(eventHandler: { counter.record($0) })
        mock.simulateMatch()
        try? await Task.sleep(for: .milliseconds(80))
        await client.setPollingInterval(.milliseconds(300))
        XCTAssertEqual(counter.value, 1, "initial status is a state change")

        // Idle polls with unchanged state and no control write are not forwarded.
        try? await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(counter.value, 1)

        // After a control write, the next poll lands beyond the 50ms base window but inside
        // base + poll interval + leeway, and must be forwarded although the state is unchanged.
        let result = await client.send(.setPower(true))
        XCTAssertTrue(result.acknowledged)
        try? await Task.sleep(for: .milliseconds(600))
        let afterWindow = counter.value
        XCTAssertGreaterThanOrEqual(afterWindow, 2)

        // Once the window has passed, unchanged polls go quiet again.
        try? await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(counter.value, afterWindow)
        await client.stop()
    }

    func testInitialConnectQueriesStatusAndCoalescesPerCommandByte() async {
        let mock = MockHIDBackend()
        let client = ScreenBarHIDClient(
            backend: mock,
            timing: .init(ackTimeout: .milliseconds(80), minimumCommandSpacing: .milliseconds(40))
        )

        await client.start()
        await client.enqueue(.setBrightness(20))
        await client.enqueue(.setColorTemperature(3500))
        await client.enqueue(.setBrightness(50))
        mock.simulateMatch()
        let finalResult = await client.send(.setBrightness(75))
        let cctCheck = await client.send(.setPower(true))

        XCTAssertTrue(finalResult.acknowledged)
        XCTAssertTrue(cctCheck.acknowledged)

        let commandsSent = mock.writtenReports.map { $0.bytes[2] }
        XCTAssertEqual(commandsSent, [0x20, 0x04, 0x03, 0x07])
        XCTAssertEqual(mock.writtenReports[1].bytes[5], 75)

        for idx in 1..<mock.writtenReports.count {
            let delta = mock.writtenReports[idx].instant - mock.writtenReports[idx - 1].instant
            XCTAssertGreaterThanOrEqual(delta, .milliseconds(35))
        }

        let state = await client.latestState
        XCTAssertEqual(state?.brightness, 65)
        XCTAssertEqual(state?.colorTemperature, 4500)
        await client.stop()
    }

    func testAckTimeoutAdvancesQueueWithoutDeadlock() async {
        let mock = MockHIDBackend()
        mock.autoAcknowledge = false
        let client = ScreenBarHIDClient(
            backend: mock,
            timing: .init(ackTimeout: .milliseconds(50), minimumCommandSpacing: .milliseconds(20))
        )

        await client.start()
        mock.simulateMatch()
        try? await Task.sleep(for: .milliseconds(40))

        let res = await client.send(.setPower(true))
        XCTAssertTrue(res.sent)
        XCTAssertFalse(res.acknowledged)
        XCTAssertEqual(mock.writtenReports.map { $0.bytes[2] }, [0x20, 0x07])
        await client.stop()
    }

    func testStaleWriteAndSystemWakePreserveFireAndForgetCommandsAcrossReconnect() async {
        let mock = MockHIDBackend()
        let client = ScreenBarHIDClient(
            backend: mock,
            timing: .init(ackTimeout: .milliseconds(80), minimumCommandSpacing: .milliseconds(20))
        )

        await client.start()
        mock.simulateMatch()
        try? await Task.sleep(for: .milliseconds(80))
        mock.writtenReports.removeAll()

        // 1. Fire-and-forget enqueue hitting a stale write failure must be preserved across rematch.
        mock.nextWriteStatus = kIOReturnNotResponding
        await client.enqueue(.setPresence(true))
        try? await Task.sleep(for: .milliseconds(30))

        let connectedAfterFailure = await client.isConnected
        XCTAssertFalse(connectedAfterFailure)

        await client.enqueue(.setVideoMode(true))
        XCTAssertTrue(mock.writtenReports.isEmpty)

        // Re-enumerate: must query status (0x20) first, then deliver preserved setPresence (0x06) and setVideoMode (0x09)
        mock.simulateMatch()
        try? await Task.sleep(for: .milliseconds(160))
        XCTAssertEqual(mock.writtenReports.map { $0.bytes[2] }, [0x20, 0x06, 0x09])

        // 2. In-flight unacknowledged fire-and-forget command interrupted by `handleSystemWake()` must also re-queue.
        mock.writtenReports.removeAll()
        mock.autoAcknowledge = false
        await client.enqueue(.setPower(true))
        try? await Task.sleep(for: .milliseconds(35))
        XCTAssertEqual(mock.writtenReports.map { $0.bytes[2] }, [0x07])

        await client.handleSystemWake()
        mock.writtenReports.removeAll()
        mock.autoAcknowledge = true
        mock.simulateMatch()
        try? await Task.sleep(for: .milliseconds(140))
        XCTAssertEqual(mock.writtenReports.map { $0.bytes[2] }, [0x20, 0x07])

        await client.stop()
    }
}
