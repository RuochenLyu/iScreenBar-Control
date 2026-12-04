import Foundation
import Observation

/// Abstraction over `ScreenBarHIDClient` so `LightStore` state reconciliation,
/// sleep suppression, and camera sync can be deterministically unit-tested.
public protocol HIDClientManaging: Sendable {
    var isConnected: Bool { get async }
    var latestState: LightState? { get async }
    func start(eventHandler: (@Sendable (ScreenBarHIDEvent) -> Void)?) async
    func stop() async
    func setPollingInterval(_ interval: Duration?) async
    func handleSystemWake() async
    func enqueue(_ command: ScreenBarCommand) async
    func enqueueBatch(_ commands: [ScreenBarCommand]) async
    func send(_ command: ScreenBarCommand) async -> CommandSendResult
}

extension ScreenBarHIDClient: HIDClientManaging {}

/// Central `@MainActor @Observable` store coordinating UI state, value-based reconciliation,
/// display-sleep radar suppression, camera Video Mode sync, and official-app conflict state
///.
@MainActor
@Observable
public final class LightStore {
    private struct PendingTarget<Value: Equatable> {
        var value: Value
        var expiresAt: ContinuousClock.Instant
    }

    private enum HIDOperation: Sendable {
        case start(@Sendable (ScreenBarHIDEvent) -> Void)
        case setPolling(Duration?)
        case enqueue(ScreenBarCommand)
        case enqueueBatch([ScreenBarCommand])
        case systemWake
    }

    // MARK: - Observable UI State

    public private(set) var isConnected: Bool = false
    public private(set) var isPowerOn: Bool = false
    public private(set) var brightness: Int = 65
    public private(set) var colorTemperature: Int = 4500
    public private(set) var isAutoDimming: Bool = false
    public private(set) var isPresenceEnabled: Bool = false
    public private(set) var isVideoMode: Bool = false
    public private(set) var selectedPreset: LightPreset? = nil
    public private(set) var isOfficialAppRunning: Bool = false

    public var sleepSyncEnabled: Bool {
        didSet {
            guard sleepSyncEnabled != oldValue else { return }
            preferences.sleepSyncEnabled = sleepSyncEnabled
            if !sleepSyncEnabled {
                activeSuppressionTask?.cancel()
                activeSuppressionTask = nil
                restorePresenceAndClearSuppressionRecord()
            }
        }
    }

    public var cameraSyncEnabled: Bool {
        didSet {
            guard cameraSyncEnabled != oldValue else { return }
            preferences.cameraSyncEnabled = cameraSyncEnabled
            if cameraSyncEnabled {
                startCameraMonitorIfNeeded()
                evaluateCameraSync()
            } else {
                stopCameraMonitorIfNeeded()
                if videoSetByApp {
                    videoSetByApp = false
                    if isConnected, isVideoMode, preferences.suppressionRecord == nil {
                        applyLocalVideoMode(false)
                    }
                }
            }
        }
    }

    /// Away timeout and sensitivity cannot be read back from the lamp (DESIGN.md §7), so the
    /// persisted preference is the source of truth and travels with every "Presence on".
    public var presenceAwayTimeout: PresenceAwayTimeout {
        didSet {
            guard presenceAwayTimeout != oldValue else { return }
            preferences.presenceAwayTimeout = presenceAwayTimeout
            reapplyPresenceTuningIfActive()
        }
    }

    public var presenceSensitivity: PresenceSensitivity {
        didSet {
            guard presenceSensitivity != oldValue else { return }
            preferences.presenceSensitivity = presenceSensitivity
            reapplyPresenceTuningIfActive()
        }
    }

    public private(set) var isPopoverOpen: Bool = false

    // MARK: - Internal Reconciliation & Automation State

    private let hidClient: any HIDClientManaging
    private let preferences: any PreferencesManaging
    private let displaySleepMonitor: any DisplaySleepMonitoring
    private let cameraMonitor: any CameraActivityMonitoring
    private let officialAppMonitor: any OfficialAppMonitoring
    private let nowProvider: () -> ContinuousClock.Instant

    private let reconciliationWindow: Duration
    private let autoDimmingReconciliationWindow: Duration = .milliseconds(3500)

    private var pendingPower: PendingTarget<Bool>?
    private var pendingBrightness: PendingTarget<Int>?
    private var pendingColorTemperature: PendingTarget<Int>?
    private var pendingAutoDimming: PendingTarget<Bool>?
    private var pendingPresence: PendingTarget<Bool>?
    private var pendingVideoMode: PendingTarget<Bool>?

    private var isDraggingBrightness: Bool = false
    private var isDraggingColorTemperature: Bool = false

    /// Settled read-back baseline for the active preset so firmware quantization does not clear it,
    /// latched once upon convergence so gradual external touch steps cannot drift it.
    private var presetBaseline: (brightness: Int, colorTemperature: Int)?
    private var hasSettledPresetBaseline: Bool = false

    /// Single-flag camera Video Mode tracking.
    public private(set) var videoSetByApp: Bool = false
    private var isCameraActive: Bool = false
    private var isCameraMonitorRunning: Bool = false
    private var isStarted: Bool = false
    private var hasReceivedInitialStatusSinceConnect: Bool = false

    /// Serial FIFO command channel from `@MainActor` to `hidClient` (avoids per-tick Task spawns & reordering).
    private var hidStreamContinuation: AsyncStream<HIDOperation>.Continuation?
    private var hidStreamWorkerTask: Task<Void, Never>?
    private var activeSuppressionTask: Task<Void, Never>?

    public init(
        hidClient: any HIDClientManaging = ScreenBarHIDClient(),
        preferences: any PreferencesManaging = UserDefaultsPreferences(),
        displaySleepMonitor: any DisplaySleepMonitoring = DisplaySleepMonitor(),
        cameraMonitor: any CameraActivityMonitoring = CameraActivityMonitor(),
        officialAppMonitor: any OfficialAppMonitoring = OfficialAppMonitor(),
        reconciliationWindow: Duration = .seconds(1),
        nowProvider: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.hidClient = hidClient
        self.preferences = preferences
        self.displaySleepMonitor = displaySleepMonitor
        self.cameraMonitor = cameraMonitor
        self.officialAppMonitor = officialAppMonitor
        self.reconciliationWindow = reconciliationWindow
        self.nowProvider = nowProvider
        self.sleepSyncEnabled = preferences.sleepSyncEnabled
        self.cameraSyncEnabled = preferences.cameraSyncEnabled
        self.presenceAwayTimeout = preferences.presenceAwayTimeout
        self.presenceSensitivity = preferences.presenceSensitivity
        self.isOfficialAppRunning = officialAppMonitor.isOfficialAppRunning
    }

    // MARK: - Lifecycle

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        let (stream, continuation) = AsyncStream<HIDOperation>.makeStream()
        self.hidStreamContinuation = continuation
        let client = self.hidClient
        self.hidStreamWorkerTask = Task {
            for await op in stream {
                switch op {
                case let .start(handler):
                    await client.start(eventHandler: handler)
                case let .setPolling(interval):
                    await client.setPollingInterval(interval)
                case let .enqueue(cmd):
                    await client.enqueue(cmd)
                case let .enqueueBatch(cmds):
                    await client.enqueueBatch(cmds)
                case .systemWake:
                    await client.handleSystemWake()
                }
            }
        }

        officialAppMonitor.start { [weak self] running in
            guard let self, self.isOfficialAppRunning != running else { return }
            self.isOfficialAppRunning = running
        }

        displaySleepMonitor.start { [weak self] event in
            self?.handlePowerSleepEvent(event)
        }

        if cameraSyncEnabled {
            startCameraMonitorIfNeeded()
        }

        submitHID(.setPolling(desiredPollingInterval))
        submitHID(.start { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleHIDEvent(event)
            }
        })
    }

    public func stop() async {
        guard isStarted else { return }
        isStarted = false
        activeSuppressionTask?.cancel()
        activeSuppressionTask = nil
        displaySleepMonitor.stop()
        stopCameraMonitorIfNeeded()
        officialAppMonitor.stop()

        hidStreamContinuation?.finish()
        hidStreamContinuation = nil
        await hidStreamWorkerTask?.value
        hidStreamWorkerTask = nil
        await hidClient.stop()
    }

    private func startCameraMonitorIfNeeded() {
        guard isStarted, !isCameraMonitorRunning else { return }
        isCameraMonitorRunning = true
        cameraMonitor.start { [weak self] active in
            guard let self else { return }
            self.isCameraActive = active
            self.evaluateCameraSync()
        }
        isCameraActive = cameraMonitor.isCameraActive
    }

    private func stopCameraMonitorIfNeeded() {
        guard isCameraMonitorRunning else { return }
        isCameraMonitorRunning = false
        cameraMonitor.stop()
        isCameraActive = false
    }

    private var desiredPollingInterval: Duration? {
        if displaySleepMonitor.isDisplayAsleep {
            return nil
        }
        return isPopoverOpen ? .seconds(1) : .seconds(4)
    }

    private func syncPollingInterval(queryNow: Bool = false) {
        submitHID(.setPolling(desiredPollingInterval))
        if queryNow {
            submitHID(.enqueue(.queryStatus))
        }
    }

    /// Invoked from `applicationWillTerminate`: if a suppression record exists, restores Presence
    /// and clears the record.
    ///
    /// The record is cleared only once the lamp acknowledges the restore. Presence persists across
    /// power cycles, so if the command cannot be delivered the record is kept
    /// and the next launch restores it.
    public func prepareForTermination() async {
        activeSuppressionTask?.cancel()
        activeSuppressionTask = nil
        guard let record = preferences.suppressionRecord else { return }
        guard record.radarWasOn else {
            preferences.suppressionRecord = nil
            return
        }
        guard isConnected else { return }
        let result = await hidClient.send(presenceOnCommand)
        if result.acknowledged, result.commandSucceeded {
            preferences.suppressionRecord = nil
        }
    }

    public func setPopoverOpen(_ open: Bool) {
        guard isPopoverOpen != open else { return }
        isPopoverOpen = open
        if !open {
            endBrightnessDrag()
            endColorTemperatureDrag()
        }
        syncPollingInterval(queryNow: open)
    }

    // MARK: - User Control Actions

    public func togglePower() {
        guard isConnected else { return }
        let target = !isPowerOn
        isPowerOn = target
        pendingPower = makePending(target)
        enqueueCommands([.setPower(target), .queryStatus])
    }

    public func selectPreset(_ preset: LightPreset) {
        guard isConnected else { return }
        var commands: [ScreenBarCommand] = []
        if !isPowerOn {
            isPowerOn = true
            pendingPower = makePending(true)
            commands.append(.setPower(true))
        }

        if isAutoDimming {
            isAutoDimming = false
        }
        pendingAutoDimming = makePending(false)

        if brightness != preset.brightness {
            brightness = preset.brightness
        }
        pendingBrightness = makePending(preset.brightness)
        commands.append(.setBrightness(preset.brightness))

        if colorTemperature != preset.colorTemperature {
            colorTemperature = preset.colorTemperature
        }
        pendingColorTemperature = makePending(preset.colorTemperature)
        commands.append(.setColorTemperature(preset.colorTemperature))

        if selectedPreset != preset {
            selectedPreset = preset
        }
        presetBaseline = (preset.brightness, preset.colorTemperature)
        hasSettledPresetBaseline = false

        commands.append(.queryStatus)
        enqueueCommands(commands)
    }

    public func setBrightness(_ newValue: Int, isDragging: Bool) {
        guard isConnected else { return }
        let clamped = newValue.clamped(to: ScreenBarProtocol.brightnessRange)
        if isDragging, clamped == brightness, isPowerOn, !isAutoDimming, selectedPreset == nil {
            isDraggingBrightness = true
            return
        }
        isDraggingBrightness = isDragging
        if selectedPreset != nil {
            selectedPreset = nil
        }
        presetBaseline = nil
        hasSettledPresetBaseline = false

        var commands: [ScreenBarCommand] = []
        if !isPowerOn {
            isPowerOn = true
            pendingPower = makePending(true)
            commands.append(.setPower(true))
        }

        // Writing brightness exits Auto Dimming.
        if isAutoDimming {
            isAutoDimming = false
            pendingAutoDimming = makePending(false)
        }

        if brightness != clamped {
            brightness = clamped
        }
        pendingBrightness = makePending(clamped)
        commands.append(.setBrightness(clamped))
        if !isDragging {
            commands.append(.queryStatus)
        }
        enqueueCommands(commands)
    }

    public func endBrightnessDrag() {
        guard isDraggingBrightness else { return }
        isDraggingBrightness = false
        pendingBrightness = makePending(brightness)
        enqueueCommands([.queryStatus])
    }

    public func setColorTemperature(_ newKelvin: Int, isDragging: Bool) {
        guard isConnected else { return }
        let clamped = newKelvin.clamped(to: ScreenBarProtocol.colorTemperatureRange)
        if isDragging, clamped == colorTemperature, isPowerOn, selectedPreset == nil {
            isDraggingColorTemperature = true
            return
        }
        isDraggingColorTemperature = isDragging
        if selectedPreset != nil {
            selectedPreset = nil
        }
        presetBaseline = nil
        hasSettledPresetBaseline = false

        var commands: [ScreenBarCommand] = []
        if !isPowerOn {
            isPowerOn = true
            pendingPower = makePending(true)
            commands.append(.setPower(true))
        }

        // Measured on hardware: writing color temperature does NOT exit Auto Dimming.
        if colorTemperature != clamped {
            colorTemperature = clamped
        }
        pendingColorTemperature = makePending(clamped)
        commands.append(.setColorTemperature(clamped))
        if !isDragging {
            commands.append(.queryStatus)
        }
        enqueueCommands(commands)
    }

    public func endColorTemperatureDrag() {
        guard isDraggingColorTemperature else { return }
        isDraggingColorTemperature = false
        pendingColorTemperature = makePending(colorTemperature)
        enqueueCommands([.queryStatus])
    }

    public func toggleAutoDimming() {
        guard isConnected else { return }
        if isAutoDimming {
            let targetBri = brightness.clamped(to: ScreenBarProtocol.brightnessRange)
            var commands: [ScreenBarCommand] = []
            if !isPowerOn {
                isPowerOn = true
                pendingPower = makePending(true)
                commands.append(.setPower(true))
            }
            isAutoDimming = false
            pendingAutoDimming = makePending(false)
            pendingBrightness = makePending(targetBri)
            commands.append(.setBrightness(targetBri))
            commands.append(.queryStatus)
            enqueueCommands(commands)
        } else {
            if selectedPreset != nil {
                selectedPreset = nil
            }
            presetBaseline = nil
            hasSettledPresetBaseline = false
            var commands: [ScreenBarCommand] = []
            if !isPowerOn {
                isPowerOn = true
                pendingPower = makePending(true)
                commands.append(.setPower(true))
            }
            isAutoDimming = true
            pendingAutoDimming = PendingTarget(
                value: true,
                expiresAt: nowProvider() + autoDimmingReconciliationWindow
            )
            commands.append(.enterAutoDimming)
            commands.append(.queryStatus)
            enqueueCommands(commands)
        }
    }

    public func togglePresence() {
        guard isConnected else { return }
        let target = !isPresenceEnabled
        isPresenceEnabled = target
        pendingPresence = makePending(target)
        enqueueCommands([target ? presenceOnCommand : .setPresence(false), .queryStatus])
    }

    public func setPresenceEnabled(_ enabled: Bool) {
        guard isPresenceEnabled != enabled else { return }
        togglePresence()
    }

    private var presenceOnCommand: ScreenBarCommand {
        .setPresence(
            true,
            tuning: PresenceTuning(awayTimeout: presenceAwayTimeout, sensitivity: presenceSensitivity)
        )
    }

    /// A changed timeout or sensitivity reaches the lamp at once only while Presence is on.
    /// Otherwise (off, suppressed for display sleep, disconnected) the next "Presence on" carries it.
    private func reapplyPresenceTuningIfActive() {
        guard isConnected, isPresenceEnabled, preferences.suppressionRecord == nil else { return }
        pendingPresence = makePending(true)
        enqueueCommands([presenceOnCommand, .queryStatus])
    }

    public func toggleVideoMode() {
        guard isConnected else { return }
        // User manual override stops camera automation interference.
        videoSetByApp = false
        let target = !isVideoMode
        var commands: [ScreenBarCommand] = []
        if target, !isPowerOn {
            isPowerOn = true
            pendingPower = makePending(true)
            commands.append(.setPower(true))
        }
        isVideoMode = target
        pendingVideoMode = makePending(target)
        commands.append(.setVideoMode(target))
        commands.append(.queryStatus)
        enqueueCommands(commands)
    }

    // MARK: - HID Event Handling & Value-Based Reconciliation

    func handleHIDEvent(_ event: ScreenBarHIDEvent) {
        switch event {
        case let .connectionChanged(connected):
            if isConnected != connected {
                isConnected = connected
            }
            if connected {
                hasReceivedInitialStatusSinceConnect = false
            } else {
                isDraggingBrightness = false
                isDraggingColorTemperature = false
                clearAllPendingTargets()
            }

        case let .statusReceived(state):
            let isFirstStatusAfterConnect = !hasReceivedInitialStatusSinceConnect
            hasReceivedInitialStatusSinceConnect = true
            reconcileHardwareState(state)
            if isFirstStatusAfterConnect {
                reconcileSuppressionOnConnect(latestHardwareState: state)
            }

        case .frameReceived:
            break
        }
    }

    private func reconcileHardwareState(_ state: LightState) {
        let now = nowProvider()
        let previousPower = isPowerOn

        if let resolved = resolvePending(&pendingPower, incoming: state.isPowerOn, now: now),
           isPowerOn != resolved {
            isPowerOn = resolved
        }

        if let resolved = resolvePending(&pendingAutoDimming, incoming: state.isAutoDimming, now: now),
           isAutoDimming != resolved {
            isAutoDimming = resolved
        }

        if let resolved = resolvePending(&pendingPresence, incoming: state.isPresenceEnabled, now: now),
           isPresenceEnabled != resolved {
            isPresenceEnabled = resolved
        }

        let hadNoPendingVideo = (pendingVideoMode == nil)
        if let resolved = resolvePending(&pendingVideoMode, incoming: state.isVideoMode, now: now) {
            if hadNoPendingVideo, videoSetByApp, resolved != isVideoMode {
                videoSetByApp = false
            }
            if isVideoMode != resolved {
                isVideoMode = resolved
            }
        }

        if !isDraggingBrightness, state.brightness >= 1,
           let resolved = resolvePending(&pendingBrightness, incoming: state.brightness, now: now),
           brightness != resolved {
            brightness = resolved
        }

        if !isDraggingColorTemperature,
           ScreenBarProtocol.colorTemperatureRange.contains(state.colorTemperature),
           let resolved = resolvePending(&pendingColorTemperature, incoming: state.colorTemperature, now: now),
           colorTemperature != resolved {
            colorTemperature = resolved
        }

        // Preset highlight tracking:
        // Latch quantized hardware baseline once upon initial convergence; clear on any later external change.
        if selectedPreset != nil {
            if isAutoDimming {
                selectedPreset = nil
                presetBaseline = nil
                hasSettledPresetBaseline = false
            } else if pendingBrightness == nil, pendingColorTemperature == nil,
                      !isDraggingBrightness, !isDraggingColorTemperature,
                      let baseline = presetBaseline {
                if !hasSettledPresetBaseline {
                    let briDiff = abs(brightness - baseline.brightness)
                    let cctDiff = abs(colorTemperature - baseline.colorTemperature)
                    if briDiff > 2 || cctDiff > 100 {
                        selectedPreset = nil
                        presetBaseline = nil
                    } else {
                        presetBaseline = (brightness, colorTemperature)
                        hasSettledPresetBaseline = true
                    }
                } else if brightness != baseline.brightness || colorTemperature != baseline.colorTemperature {
                    selectedPreset = nil
                    presetBaseline = nil
                    hasSettledPresetBaseline = false
                }
            }
        }

        if !previousPower, isPowerOn {
            evaluateCameraSync()
        }
    }

    private func resolvePending<Value: Equatable>(
        _ pending: inout PendingTarget<Value>?,
        incoming: Value,
        now: ContinuousClock.Instant
    ) -> Value? {
        guard let current = pending else {
            return incoming
        }
        if incoming == current.value || now >= current.expiresAt {
            pending = nil
            return incoming
        }
        return nil
    }

    // MARK: - Display Sleep & Radar Suppression

    func handlePowerSleepEvent(_ event: PowerSleepEvent) {
        switch event {
        case .screensDidSleep, .systemWillSleep:
            syncPollingInterval()
            guard activeSuppressionTask == nil else { return }
            activeSuppressionTask = Task { [weak self] in
                defer { self?.activeSuppressionTask = nil }
                await self?.suppressForDisplaySleepIfNeeded()
            }

        case .screensDidWake:
            activeSuppressionTask?.cancel()
            activeSuppressionTask = nil
            syncPollingInterval(queryNow: preferences.suppressionRecord == nil)
            wakeFromDisplaySleepIfNeeded()

        case .systemDidWake:
            // Mark handle stale after system wake; NEVER power lamp on here.
            submitHID(.systemWake)
        }
    }

    private func suppressForDisplaySleepIfNeeded() async {
        guard sleepSyncEnabled, isConnected, displaySleepMonitor.isDisplayAsleep else { return }

        if let existing = preferences.suppressionRecord {
            applySuppressionCommands(for: existing)
            return
        }

        let queryResult = await hidClient.send(.queryStatus)
        // Re-verify after async suspension in case `screensDidWake` or user toggle occurred mid-query.
        guard !Task.isCancelled,
              displaySleepMonitor.isDisplayAsleep,
              sleepSyncEnabled,
              isConnected,
              preferences.suppressionRecord == nil
        else {
            return
        }

        let snapshot: LightState
        if queryResult.acknowledged, let fresh = await hidClient.latestState {
            snapshot = fresh
        } else if let cached = await hidClient.latestState {
            snapshot = cached
        } else {
            snapshot = LightState(
                isPowerOn: isPowerOn,
                isAutoDimming: isAutoDimming,
                isPresenceEnabled: isPresenceEnabled,
                isVideoMode: isVideoMode,
                brightness: brightness,
                colorTemperature: colorTemperature
            )
        }

        let record = SuppressionRecord(
            radarWasOn: snapshot.isPresenceEnabled,
            lampWasOn: snapshot.isPowerOn
        )
        // Persist in UserDefaults BEFORE sending any command.
        preferences.suppressionRecord = record
        applySuppressionCommands(for: record)
    }

    private func applySuppressionCommands(for record: SuppressionRecord) {
        var commands: [ScreenBarCommand] = []
        if record.radarWasOn {
            if isPresenceEnabled { isPresenceEnabled = false }
            pendingPresence = makePending(false)
            commands.append(.setPresence(false))
        }
        if record.lampWasOn {
            if isPowerOn { isPowerOn = false }
            pendingPower = makePending(false)
            commands.append(.setPower(false))
        }
        guard !commands.isEmpty else { return }
        commands.append(.queryStatus)
        enqueueCommands(commands)
    }

    private func wakeFromDisplaySleepIfNeeded() {
        guard isConnected else { return }
        guard let record = preferences.suppressionRecord else {
            evaluateCameraSync()
            return
        }

        var commands: [ScreenBarCommand] = []
        if record.radarWasOn {
            if !isPresenceEnabled { isPresenceEnabled = true }
            pendingPresence = makePending(true)
            commands.append(presenceOnCommand)
        }
        if record.lampWasOn || record.radarWasOn {
            if !isPowerOn { isPowerOn = true }
            pendingPower = makePending(true)
            commands.append(.setPower(true))
        }

        preferences.suppressionRecord = nil
        if !commands.isEmpty {
            commands.append(.queryStatus)
            enqueueCommands(commands)
        }
        evaluateCameraSync()
    }

    private func reconcileSuppressionOnConnect(latestHardwareState state: LightState) {
        if let record = preferences.suppressionRecord {
            if !sleepSyncEnabled {
                // The setting was turned off while the device was absent: restore presence only.
                restorePresenceAndClearSuppressionRecord()
            } else if !displaySleepMonitor.isDisplayAsleep {
                wakeFromDisplaySleepIfNeeded()
            } else if record.radarWasOn, state.isPresenceEnabled {
                isPresenceEnabled = false
                pendingPresence = makePending(false)
                enqueueCommands([.setPresence(false), .queryStatus])
            }
        } else if sleepSyncEnabled, displaySleepMonitor.isDisplayAsleep {
            let record = SuppressionRecord(
                radarWasOn: state.isPresenceEnabled,
                lampWasOn: state.isPowerOn
            )
            preferences.suppressionRecord = record
            applySuppressionCommands(for: record)
        } else {
            evaluateCameraSync()
        }
    }

    private func restorePresenceAndClearSuppressionRecord() {
        guard let record = preferences.suppressionRecord else { return }
        // With the radar to restore and no device, keep the record: `reconcileSuppressionOnConnect`
        // finishes the restore when the lamp reappears (or on the next launch).
        if record.radarWasOn, !isConnected { return }
        preferences.suppressionRecord = nil
        if record.radarWasOn {
            if !isPresenceEnabled { isPresenceEnabled = true }
            pendingPresence = makePending(true)
            enqueueCommands([presenceOnCommand, .queryStatus])
        }
    }

    // MARK: - Camera Activity → Video Mode

    private func evaluateCameraSync() {
        guard preferences.suppressionRecord == nil, isConnected else { return }

        if isCameraActive {
            if cameraSyncEnabled, isPowerOn, !isVideoMode {
                videoSetByApp = true
                applyLocalVideoMode(true)
            }
        } else if videoSetByApp {
            videoSetByApp = false
            if isVideoMode {
                applyLocalVideoMode(false)
            }
        }
    }

    private func applyLocalVideoMode(_ enabled: Bool) {
        if isVideoMode != enabled {
            isVideoMode = enabled
        }
        pendingVideoMode = makePending(enabled)
        enqueueCommands([.setVideoMode(enabled), .queryStatus])
    }

    // MARK: - Helpers

    private func makePending<Value: Equatable>(_ value: Value) -> PendingTarget<Value> {
        PendingTarget(value: value, expiresAt: nowProvider() + reconciliationWindow)
    }

    private func clearAllPendingTargets() {
        pendingPower = nil
        pendingBrightness = nil
        pendingColorTemperature = nil
        pendingAutoDimming = nil
        pendingPresence = nil
        pendingVideoMode = nil
    }

    private func submitHID(_ operation: HIDOperation) {
        if let hidStreamContinuation {
            hidStreamContinuation.yield(operation)
        } else {
            let client = hidClient
            Task {
                switch operation {
                case let .start(handler):
                    await client.start(eventHandler: handler)
                case let .setPolling(interval):
                    await client.setPollingInterval(interval)
                case let .enqueue(cmd):
                    await client.enqueue(cmd)
                case let .enqueueBatch(cmds):
                    await client.enqueueBatch(cmds)
                case .systemWake:
                    await client.handleSystemWake()
                }
            }
        }
    }

    private func enqueueCommands(_ commands: [ScreenBarCommand]) {
        guard !commands.isEmpty else { return }
        if commands.count == 1, let single = commands.first {
            submitHID(.enqueue(single))
        } else {
            submitHID(.enqueueBatch(commands))
        }
    }
}
