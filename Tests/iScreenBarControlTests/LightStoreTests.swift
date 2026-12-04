import Dispatch
import Foundation
import XCTest
@testable import iScreenBarControl

@MainActor
private final class SpyPreferences: PreferencesManaging {
    var sleepSyncEnabled: Bool = true
    var cameraSyncEnabled: Bool = true
    var presenceAwayTimeout: PresenceAwayTimeout = .default
    var presenceSensitivity: PresenceSensitivity = .default
    var onSuppressionWrite: ((SuppressionRecord?) -> Void)?
    private var storage: SuppressionRecord?

    var suppressionRecord: SuppressionRecord? {
        get { storage }
        set {
            storage = newValue
            onSuppressionWrite?(newValue)
        }
    }
}

@MainActor
private final class MockDisplaySleepMonitor: DisplaySleepMonitoring {
    var isDisplayAsleep: Bool = false
    private var handler: (@MainActor (PowerSleepEvent) -> Void)?

    func start(handler: @escaping @MainActor (PowerSleepEvent) -> Void) {
        self.handler = handler
    }

    func stop() {
        handler = nil
    }

    func emit(_ event: PowerSleepEvent) {
        switch event {
        case .screensDidSleep, .systemWillSleep:
            isDisplayAsleep = true
        case .screensDidWake:
            isDisplayAsleep = false
        case .systemDidWake:
            break
        }
        handler?(event)
    }
}

@MainActor
private final class MockCameraMonitor: CameraActivityMonitoring {
    var isCameraActive: Bool = false
    var startCount: Int = 0
    var stopCount: Int = 0
    private var onChange: (@MainActor (Bool) -> Void)?

    func start(onChange: @escaping @MainActor (Bool) -> Void) {
        startCount += 1
        self.onChange = onChange
    }

    func stop() {
        stopCount += 1
        onChange = nil
    }

    func simulateActive(_ active: Bool) {
        isCameraActive = active
        onChange?(active)
    }
}

@MainActor
private final class MockOfficialAppMonitor: OfficialAppMonitoring {
    var isOfficialAppRunning: Bool = false
    private var onChange: (@MainActor (Bool) -> Void)?

    func start(onChange: @escaping @MainActor (Bool) -> Void) {
        self.onChange = onChange
        onChange(isOfficialAppRunning)
    }

    func stop() {
        onChange = nil
    }
}

private actor MockHIDClient: HIDClientManaging {
    var isConnected: Bool = false
    var latestState: LightState?
    var sentCommands: [ScreenBarCommand] = []
    var pollingInterval: Duration?
    var systemWakeCount: Int = 0
    var queryDelay: Duration?
    var sendSucceeds: Bool = true
    private var eventHandler: (@Sendable (ScreenBarHIDEvent) -> Void)?

    func start(eventHandler: (@Sendable (ScreenBarHIDEvent) -> Void)?) {
        self.eventHandler = eventHandler
    }

    func stop() {
        eventHandler = nil
    }

    func setPollingInterval(_ interval: Duration?) {
        pollingInterval = interval
    }

    func handleSystemWake() {
        systemWakeCount += 1
    }

    func setQueryDelay(_ delay: Duration?) {
        queryDelay = delay
    }

    func enqueue(_ command: ScreenBarCommand) {
        sentCommands.append(command)
    }

    func enqueueBatch(_ commands: [ScreenBarCommand]) {
        sentCommands.append(contentsOf: commands)
    }

    func send(_ command: ScreenBarCommand) async -> CommandSendResult {
        sentCommands.append(command)
        if command == .queryStatus, let delay = queryDelay {
            try? await Task.sleep(for: delay)
        }
        let ok = isConnected && sendSucceeds
        return CommandSendResult(sent: isConnected, acknowledged: ok, commandSucceeded: ok)
    }

    func setSendSucceeds(_ value: Bool) {
        sendSucceeds = value
    }

    func simulateConnect(with state: LightState) {
        isConnected = true
        latestState = state
        eventHandler?(.connectionChanged(true))
        eventHandler?(.statusReceived(state))
    }

    func simulateStatus(_ state: LightState) {
        latestState = state
        eventHandler?(.statusReceived(state))
    }

    func clearSentCommands() {
        sentCommands.removeAll()
    }

    func recordedCommands() -> [ScreenBarCommand] {
        sentCommands
    }
}

@MainActor
final class LightStoreTests: XCTestCase {
    // MARK: - Value-Based Reconciliation, Popover Close Drag Reset & Preset Baseline

    func testValueBasedReconciliationAndPopoverCloseResetsStuckDrag() async {
        var now = ContinuousClock.now
        let hid = MockHIDClient()
        let store = LightStore(
            hidClient: hid,
            preferences: SpyPreferences(),
            displaySleepMonitor: MockDisplaySleepMonitor(),
            cameraMonitor: MockCameraMonitor(),
            officialAppMonitor: MockOfficialAppMonitor(),
            reconciliationWindow: .seconds(1),
            nowProvider: { now }
        )
        store.start()
        try? await Task.sleep(for: .milliseconds(20))

        await hid.simulateConnect(with: LightState(
            isPowerOn: true,
            isAutoDimming: false,
            isPresenceEnabled: true,
            isVideoMode: false,
            brightness: 40,
            colorTemperature: 3500
        ))
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(store.brightness, 40)

        store.setBrightness(80, isDragging: false)
        XCTAssertEqual(store.brightness, 80)

        store.handleHIDEvent(.statusReceived(LightState(
            isPowerOn: true,
            isAutoDimming: false,
            isPresenceEnabled: true,
            isVideoMode: false,
            brightness: 40,
            colorTemperature: 3500
        )))
        XCTAssertEqual(store.brightness, 80)

        now += .milliseconds(1100)
        store.handleHIDEvent(.statusReceived(LightState(
            isPowerOn: true,
            isAutoDimming: false,
            isPresenceEnabled: true,
            isVideoMode: false,
            brightness: 72,
            colorTemperature: 3500
        )))
        XCTAssertEqual(store.brightness, 72)

        // Start a drag while popover is open, then close popover without ending scroll/drag:
        // closing the popover must clear `isDraggingBrightness` so hardware read-backs resume after 1s.
        store.setPopoverOpen(true)
        store.setBrightness(90, isDragging: true)
        store.setPopoverOpen(false)
        now += .milliseconds(1100)
        store.handleHIDEvent(.statusReceived(LightState(
            isPowerOn: true,
            isAutoDimming: false,
            isPresenceEnabled: true,
            isVideoMode: false,
            brightness: 55,
            colorTemperature: 3500
        )))
        XCTAssertEqual(store.brightness, 55)
        await store.stop()
    }

    func testSelectPresetLatchesQuantizedBaselineOnceAndDoesNotDrift() async {
        var now = ContinuousClock.now
        let hid = MockHIDClient()
        let store = LightStore(
            hidClient: hid,
            preferences: SpyPreferences(),
            displaySleepMonitor: MockDisplaySleepMonitor(),
            cameraMonitor: MockCameraMonitor(),
            officialAppMonitor: MockOfficialAppMonitor(),
            nowProvider: { now }
        )
        store.start()
        try? await Task.sleep(for: .milliseconds(20))

        await hid.simulateConnect(with: LightState(
            isPowerOn: false,
            isAutoDimming: true,
            isPresenceEnabled: true,
            isVideoMode: true,
            brightness: 20,
            colorTemperature: 3000
        ))
        try? await Task.sleep(for: .milliseconds(20))
        await hid.clearSentCommands()

        store.selectPreset(.focus)
        try? await Task.sleep(for: .milliseconds(30))

        let cmds = await hid.recordedCommands().filter { $0 != .queryStatus }
        XCTAssertEqual(cmds, [
            .setPower(true),
            .setBrightness(100),
            .setColorTemperature(4000)
        ])
        XCTAssertEqual(store.selectedPreset, .focus)

        // Firmware settles with 1% quantization (99%, 4000K) after pending timeout -> latched once.
        now += .milliseconds(1100)
        store.handleHIDEvent(.statusReceived(LightState(
            isPowerOn: true,
            isAutoDimming: false,
            isPresenceEnabled: true,
            isVideoMode: true,
            brightness: 99,
            colorTemperature: 4000
        )))
        XCTAssertEqual(store.selectedPreset, .focus)

        // Subsequent small external touch adjustment (97%) must clear preset rather than drifting baseline.
        store.handleHIDEvent(.statusReceived(LightState(
            isPowerOn: true,
            isAutoDimming: false,
            isPresenceEnabled: true,
            isVideoMode: true,
            brightness: 97,
            colorTemperature: 4000
        )))
        XCTAssertNil(store.selectedPreset)
        await store.stop()
    }

    // MARK: - Display Sleep & Radar Suppression

    func testDisplaySleepPersistsRecordBeforeSendingCommandsAndRestoresOnScreensWakeOnly() async {
        let hid = MockHIDClient()
        let prefs = SpyPreferences()
        let sleep = MockDisplaySleepMonitor()

        let store = LightStore(
            hidClient: hid,
            preferences: prefs,
            displaySleepMonitor: sleep,
            cameraMonitor: MockCameraMonitor(),
            officialAppMonitor: MockOfficialAppMonitor()
        )
        store.start()
        try? await Task.sleep(for: .milliseconds(20))

        await hid.simulateConnect(with: LightState(
            isPowerOn: false,
            isAutoDimming: false,
            isPresenceEnabled: true,
            isVideoMode: false,
            brightness: 65,
            colorTemperature: 4500
        ))
        try? await Task.sleep(for: .milliseconds(20))
        await hid.clearSentCommands()

        var persistedSnapshot: SuppressionRecord?
        prefs.onSuppressionWrite = { record in
            if let record {
                persistedSnapshot = record
            }
        }

        sleep.emit(.screensDidSleep)
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(persistedSnapshot, SuppressionRecord(radarWasOn: true, lampWasOn: false))
        XCTAssertEqual(prefs.suppressionRecord, SuppressionRecord(radarWasOn: true, lampWasOn: false))
        // Polling must pause while display is asleep.
        let asleepPolling = await hid.pollingInterval
        XCTAssertNil(asleepPolling)

        let sleepCmds = await hid.recordedCommands().filter { $0 != .queryStatus }
        XCTAssertEqual(sleepCmds, [.setPresence(false)])

        // Idempotent backstop: `systemWillSleep` must NOT overwrite record with `{false, false}`!
        await hid.simulateStatus(LightState(
            isPowerOn: false,
            isAutoDimming: false,
            isPresenceEnabled: false,
            isVideoMode: false,
            brightness: 65,
            colorTemperature: 4500
        ))
        sleep.emit(.systemWillSleep)
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(prefs.suppressionRecord, SuppressionRecord(radarWasOn: true, lampWasOn: false))

        // Power Nap (`systemDidWake` without `screensDidWake`) must NEVER light the lamp!
        await hid.clearSentCommands()
        sleep.emit(.systemDidWake)
        try? await Task.sleep(for: .milliseconds(30))
        let powerNapCmds = await hid.recordedCommands().filter { $0 != .queryStatus }
        XCTAssertTrue(powerNapCmds.isEmpty)
        let wakeInvalidations = await hid.systemWakeCount
        XCTAssertEqual(wakeInvalidations, 1)

        // Real display wake (`screensDidWake`): restores BOTH presence AND power on, and resumes 4s polling.
        sleep.emit(.screensDidWake)
        try? await Task.sleep(for: .milliseconds(30))
        let wakeCmds = await hid.recordedCommands().filter { $0 != .queryStatus }
        XCTAssertEqual(wakeCmds, [.setPresence(true, tuning: PresenceTuning()), .setPower(true)])
        let awakePolling = await hid.pollingInterval
        XCTAssertEqual(awakePolling, .seconds(4))
        XCTAssertNil(prefs.suppressionRecord)
        await store.stop()
    }

    func testWakeDuringSleepStatusQueryCancelsSuppression() async {
        let hid = MockHIDClient()
        await hid.setQueryDelay(.milliseconds(80))
        let prefs = SpyPreferences()
        let sleep = MockDisplaySleepMonitor()

        let store = LightStore(
            hidClient: hid,
            preferences: prefs,
            displaySleepMonitor: sleep,
            cameraMonitor: MockCameraMonitor(),
            officialAppMonitor: MockOfficialAppMonitor()
        )
        store.start()
        try? await Task.sleep(for: .milliseconds(20))

        await hid.simulateConnect(with: LightState(
            isPowerOn: true,
            isAutoDimming: false,
            isPresenceEnabled: true,
            isVideoMode: false,
            brightness: 65,
            colorTemperature: 4500
        ))
        try? await Task.sleep(for: .milliseconds(20))
        await hid.clearSentCommands()

        // Display sleeps, then wakes 20ms later while `send(.queryStatus)` (80ms) is still suspended.
        sleep.emit(.screensDidSleep)
        try? await Task.sleep(for: .milliseconds(20))
        sleep.emit(.screensDidWake)
        try? await Task.sleep(for: .milliseconds(100))

        let writeCmds = await hid.recordedCommands().filter { $0 != .queryStatus }
        XCTAssertTrue(writeCmds.isEmpty, "Waking mid-query must abort suppression rather than turning off an awake lamp")
        XCTAssertNil(prefs.suppressionRecord)
        XCTAssertTrue(store.isPowerOn)
        await store.stop()
    }

    func testCrashRecoveryRestoresOnLaunchWhenDisplayAwake() async {
        let hid = MockHIDClient()
        let prefs = SpyPreferences()
        prefs.suppressionRecord = SuppressionRecord(radarWasOn: true, lampWasOn: true)
        let sleep = MockDisplaySleepMonitor()
        sleep.isDisplayAsleep = false

        let store = LightStore(
            hidClient: hid,
            preferences: prefs,
            displaySleepMonitor: sleep,
            cameraMonitor: MockCameraMonitor(),
            officialAppMonitor: MockOfficialAppMonitor()
        )
        store.start()
        try? await Task.sleep(for: .milliseconds(20))

        await hid.simulateConnect(with: LightState(
            isPowerOn: false,
            isAutoDimming: false,
            isPresenceEnabled: false,
            isVideoMode: false,
            brightness: 65,
            colorTemperature: 4500
        ))
        try? await Task.sleep(for: .milliseconds(30))

        let cmds = await hid.recordedCommands().filter { $0 != .queryStatus }
        XCTAssertEqual(cmds, [.setPresence(true, tuning: PresenceTuning()), .setPower(true)])
        XCTAssertNil(prefs.suppressionRecord)
        await store.stop()
    }

    // MARK: - Presence restore on quit / setting off

    private static let suppressedState = LightState(
        isPowerOn: false,
        isAutoDimming: false,
        isPresenceEnabled: false,
        isVideoMode: false,
        brightness: 65,
        colorTemperature: 4500
    )

    private func makeSuppressedStore(
        hid: MockHIDClient,
        prefs: SpyPreferences
    ) async -> LightStore {
        prefs.suppressionRecord = SuppressionRecord(radarWasOn: true, lampWasOn: true)
        let sleep = MockDisplaySleepMonitor()
        sleep.isDisplayAsleep = true
        let store = LightStore(
            hidClient: hid,
            preferences: prefs,
            displaySleepMonitor: sleep,
            cameraMonitor: MockCameraMonitor(),
            officialAppMonitor: MockOfficialAppMonitor()
        )
        store.start()
        try? await Task.sleep(for: .milliseconds(20))
        return store
    }

    func testTerminationClearsSuppressionRecordOnlyAfterPresenceRestoreIsAcknowledged() async {
        let hid = MockHIDClient()
        let prefs = SpyPreferences()
        let store = await makeSuppressedStore(hid: hid, prefs: prefs)
        await hid.simulateConnect(with: Self.suppressedState)
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertNotNil(prefs.suppressionRecord)

        // Restore not acknowledged: the record must survive so the next launch can finish the job.
        await hid.setSendSucceeds(false)
        await hid.clearSentCommands()
        await store.prepareForTermination()
        var cmds = await hid.recordedCommands()
        XCTAssertTrue(cmds.contains(.setPresence(true, tuning: PresenceTuning())))
        XCTAssertEqual(prefs.suppressionRecord, SuppressionRecord(radarWasOn: true, lampWasOn: true))

        // Restore acknowledged: record cleared.
        await hid.setSendSucceeds(true)
        await hid.clearSentCommands()
        await store.prepareForTermination()
        cmds = await hid.recordedCommands()
        XCTAssertTrue(cmds.contains(.setPresence(true, tuning: PresenceTuning())))
        XCTAssertNil(prefs.suppressionRecord)
        await store.stop()
    }

    func testTerminationWhileDisconnectedKeepsSuppressionRecord() async {
        let hid = MockHIDClient()
        let prefs = SpyPreferences()
        let store = await makeSuppressedStore(hid: hid, prefs: prefs)

        await store.prepareForTermination()
        let cmds = await hid.recordedCommands()
        XCTAssertFalse(cmds.contains(.setPresence(true, tuning: PresenceTuning())))
        XCTAssertNotNil(prefs.suppressionRecord)
        await store.stop()
    }

    func testSleepSyncTurnedOffWhileDisconnectedRestoresPresenceOnReconnect() async {
        let hid = MockHIDClient()
        let prefs = SpyPreferences()
        let store = await makeSuppressedStore(hid: hid, prefs: prefs)

        store.sleepSyncEnabled = false
        XCTAssertNotNil(prefs.suppressionRecord, "no device to restore yet: the record must be kept")

        await hid.simulateConnect(with: Self.suppressedState)
        try? await Task.sleep(for: .milliseconds(30))

        let cmds = await hid.recordedCommands().filter { $0 != .queryStatus }
        XCTAssertEqual(cmds, [.setPresence(true, tuning: PresenceTuning())])
        XCTAssertNil(prefs.suppressionRecord)
        await store.stop()
    }

    // MARK: - Presence Away Timeout & Sensitivity

    private func makeConnectedStore(
        hid: MockHIDClient,
        prefs: SpyPreferences,
        presenceOn: Bool
    ) async -> LightStore {
        let store = LightStore(
            hidClient: hid,
            preferences: prefs,
            displaySleepMonitor: MockDisplaySleepMonitor(),
            cameraMonitor: MockCameraMonitor(),
            officialAppMonitor: MockOfficialAppMonitor()
        )
        store.start()
        try? await Task.sleep(for: .milliseconds(20))
        await hid.simulateConnect(with: LightState(
            isPowerOn: true,
            isAutoDimming: false,
            isPresenceEnabled: presenceOn,
            isVideoMode: false,
            brightness: 50,
            colorTemperature: 4000
        ))
        try? await Task.sleep(for: .milliseconds(30))
        await hid.clearSentCommands()
        return store
    }

    func testPresenceTuningChangeIsPersistedAndResentWhilePresenceIsOn() async {
        let hid = MockHIDClient()
        let prefs = SpyPreferences()
        let store = await makeConnectedStore(hid: hid, prefs: prefs, presenceOn: true)

        store.presenceAwayTimeout = .tenMinutes
        store.presenceSensitivity = .low
        try? await Task.sleep(for: .milliseconds(30))

        XCTAssertEqual(prefs.presenceAwayTimeout, .tenMinutes)
        XCTAssertEqual(prefs.presenceSensitivity, .low)
        XCTAssertTrue(store.isPresenceEnabled)
        let cmds = await hid.recordedCommands().filter { $0 != .queryStatus }
        XCTAssertEqual(cmds, [
            .setPresence(true, tuning: PresenceTuning(awayTimeout: .tenMinutes, sensitivity: .high)),
            .setPresence(true, tuning: PresenceTuning(awayTimeout: .tenMinutes, sensitivity: .low))
        ])
        await store.stop()
    }

    func testPresenceTuningChangeWhilePresenceIsOffOnlyPersistsAndTravelsWithNextEnable() async {
        let hid = MockHIDClient()
        let prefs = SpyPreferences()
        let store = await makeConnectedStore(hid: hid, prefs: prefs, presenceOn: false)

        store.presenceAwayTimeout = .fiveMinutes
        try? await Task.sleep(for: .milliseconds(30))
        var cmds = await hid.recordedCommands()
        XCTAssertTrue(cmds.isEmpty)
        XCTAssertEqual(prefs.presenceAwayTimeout, .fiveMinutes)

        store.setPresenceEnabled(true)
        store.setPresenceEnabled(true) // already on: no second command
        try? await Task.sleep(for: .milliseconds(30))
        cmds = await hid.recordedCommands().filter { $0 != .queryStatus }
        XCTAssertEqual(cmds, [
            .setPresence(true, tuning: PresenceTuning(awayTimeout: .fiveMinutes, sensitivity: .high))
        ])

        await hid.clearSentCommands()
        store.setPresenceEnabled(false)
        try? await Task.sleep(for: .milliseconds(30))
        cmds = await hid.recordedCommands().filter { $0 != .queryStatus }
        XCTAssertEqual(cmds, [.setPresence(false)])
        await store.stop()
    }

    // MARK: - Camera Activity Sync & Debouncer

    func testCameraSyncOneFlagLogicManualOverrideAndToggleLifecycle() async {
        let hid = MockHIDClient()
        let prefs = SpyPreferences()
        let camera = MockCameraMonitor()

        let store = LightStore(
            hidClient: hid,
            preferences: prefs,
            displaySleepMonitor: MockDisplaySleepMonitor(),
            cameraMonitor: camera,
            officialAppMonitor: MockOfficialAppMonitor()
        )
        store.start()
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(camera.startCount, 1)

        await hid.simulateConnect(with: LightState(
            isPowerOn: true,
            isAutoDimming: false,
            isPresenceEnabled: true,
            isVideoMode: false,
            brightness: 65,
            colorTemperature: 4500
        ))
        try? await Task.sleep(for: .milliseconds(20))
        await hid.clearSentCommands()

        camera.simulateActive(true)
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertTrue(store.isVideoMode)
        XCTAssertTrue(store.videoSetByApp)
        let startCmds = await hid.recordedCommands().filter { $0 != .queryStatus }
        XCTAssertEqual(startCmds, [.setVideoMode(true)])

        await hid.clearSentCommands()
        camera.simulateActive(false)
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(store.isVideoMode)
        XCTAssertFalse(store.videoSetByApp)
        let stopCmds = await hid.recordedCommands().filter { $0 != .queryStatus }
        XCTAssertEqual(stopCmds, [.setVideoMode(false)])

        camera.simulateActive(true)
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertTrue(store.videoSetByApp)

        store.toggleVideoMode()
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(store.videoSetByApp)
        XCTAssertFalse(store.isVideoMode)

        // Disabling camera sync must stop the CoreMediaIO monitor to save idle resources.
        store.cameraSyncEnabled = false
        XCTAssertEqual(camera.stopCount, 1)

        await store.stop()
    }

    func testCameraDebouncerFiltersStartAndStopBlips() {
        let queue = DispatchQueue(label: "com.aix4u.iscreenbarcontrol.camera.debouncetest")
        let exp = expectation(description: "debounced transitions")
        exp.expectedFulfillmentCount = 2

        final class EventCollector: @unchecked Sendable {
            private let lock = NSLock()
            var values: [Bool] = []
            func append(_ v: Bool) {
                lock.lock()
                values.append(v)
                lock.unlock()
            }
            func snapshot() -> [Bool] {
                lock.lock()
                defer { lock.unlock() }
                return values
            }
        }
        let collector = EventCollector()

        let debouncer = CameraActivityDebouncer(
            queue: queue,
            startDelay: .milliseconds(80),
            stopDelay: .milliseconds(140)
        ) { active in
            collector.append(active)
            exp.fulfill()
        }

        queue.async { debouncer.updateRawRunning(true) }
        queue.asyncAfter(deadline: .now() + .milliseconds(25)) { debouncer.updateRawRunning(false) }
        queue.asyncAfter(deadline: .now() + .milliseconds(50)) { debouncer.updateRawRunning(true) }
        queue.asyncAfter(deadline: .now() + .milliseconds(160)) { debouncer.updateRawRunning(false) }
        queue.asyncAfter(deadline: .now() + .milliseconds(190)) { debouncer.updateRawRunning(true) }
        queue.asyncAfter(deadline: .now() + .milliseconds(220)) { debouncer.updateRawRunning(false) }

        wait(for: [exp], timeout: 2.0)
        XCTAssertEqual(collector.snapshot(), [true, false])
    }
}
