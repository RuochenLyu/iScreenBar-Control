import Dispatch
import Foundation
import IOKit
import IOKit.hid

/// Events emitted by `ScreenBarHIDClient` across actor boundaries (`Sendable`).
public enum ScreenBarHIDEvent: Sendable, Equatable {
    case connectionChanged(Bool)
    case statusReceived(LightState)
    case frameReceived(rawBytes: [UInt8], decoded: ScreenBarInputFrame?, reportID: UInt32)
}

/// Outcome of a single queued HID command.
public struct CommandSendResult: Sendable, Equatable {
    public var sent: Bool
    public var acknowledged: Bool
    public var commandSucceeded: Bool
    public var roundTripDuration: Duration?

    public init(
        sent: Bool,
        acknowledged: Bool,
        commandSucceeded: Bool,
        roundTripDuration: Duration? = nil
    ) {
        self.sent = sent
        self.acknowledged = acknowledged
        self.commandSucceeded = commandSucceeded
        self.roundTripDuration = roundTripDuration
    }
}

/// Abstraction over `IOHIDManager` / `IOHIDDevice` so queue, coalescing, and reconnect behavior
/// can be deterministically unit-tested without hardware. Never runs off the client's serial queue.
protocol HIDTransportBackend: AnyObject {
    func start(
        onQueue queue: DispatchSerialQueue,
        onMatched: @escaping @Sendable () -> Void,
        onRemoved: @escaping @Sendable () -> Void,
        onInputReport: @escaping @Sendable (_ reportID: UInt32, _ bytes: [UInt8]) -> Void
    )
    func stop()
    func invalidateCurrentDevice()
    func writeOutputReport(_ bytes: [UInt8]) -> IOReturn
}

/// Production `IOKit.hid` backend bound to `ScreenBarHIDClient`'s serial `DispatchQueue`.
/// Opens the lamp strictly with `kIOHIDOptionsTypeNone` (never seizes) and writes only report `0x01`.
/// `@unchecked Sendable`: every member is touched only on that serial queue.
final class IOKitHIDTransportBackend: HIDTransportBackend, @unchecked Sendable {
    private final class ManagerSession {
        let manager: IOHIDManager
        var activeDevice: IOHIDDevice?
        var isCancelled: Bool = false

        var onMatched: (@Sendable () -> Void)?
        var onRemoved: (@Sendable () -> Void)?
        var onInputReport: (@Sendable (UInt32, [UInt8]) -> Void)?

        init(
            queue: DispatchSerialQueue,
            onMatched: @escaping @Sendable () -> Void,
            onRemoved: @escaping @Sendable () -> Void,
            onInputReport: @escaping @Sendable (UInt32, [UInt8]) -> Void
        ) {
            let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            self.manager = mgr
            self.onMatched = onMatched
            self.onRemoved = onRemoved
            self.onInputReport = onInputReport

            let matching: [String: Any] = [
                kIOHIDVendorIDKey as String: ScreenBarProtocol.vendorID,
                kIOHIDProductIDKey as String: ScreenBarProtocol.productID,
                kIOHIDDeviceUsagePageKey as String: ScreenBarProtocol.usagePage
            ]
            IOHIDManagerSetDeviceMatching(mgr, matching as CFDictionary)

            let context = Unmanaged.passUnretained(self).toOpaque()

            IOHIDManagerRegisterDeviceMatchingCallback(
                mgr,
                { ctx, _, _, device in
                    guard let ctx else { return }
                    let session = Unmanaged<ManagerSession>.fromOpaque(ctx).takeUnretainedValue()
                    session.handleMatched(device)
                },
                context
            )

            IOHIDManagerRegisterDeviceRemovalCallback(
                mgr,
                { ctx, _, _, device in
                    guard let ctx else { return }
                    let session = Unmanaged<ManagerSession>.fromOpaque(ctx).takeUnretainedValue()
                    session.handleRemoved(device)
                },
                context
            )

            IOHIDManagerRegisterInputReportCallback(
                mgr,
                { ctx, _, _, _, reportID, report, reportLength in
                    guard let ctx, Int(bitPattern: report) != 0 else { return }
                    let session = Unmanaged<ManagerSession>.fromOpaque(ctx).takeUnretainedValue()
                    session.handleInputReport(
                        reportID: reportID,
                        report: report,
                        reportLength: reportLength
                    )
                },
                context
            )

            IOHIDManagerSetDispatchQueue(mgr, queue)
        }

        func activate() {
            guard !isCancelled else { return }
            let mgr = manager
            let retainedSession = Unmanaged.passRetained(self)
            let retainedManager = Unmanaged.passRetained(mgr)
            IOHIDManagerSetCancelHandler(mgr) {
                let mgrRef = retainedManager.takeUnretainedValue()
                IOHIDManagerClose(mgrRef, IOOptionBits(kIOHIDOptionsTypeNone))
                retainedManager.release()
                retainedSession.release()
            }

            _ = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            IOHIDManagerActivate(mgr)
        }

        func cancel() {
            guard !isCancelled else { return }
            isCancelled = true
            activeDevice = nil
            onMatched = nil
            onRemoved = nil
            onInputReport = nil
            IOHIDManagerCancel(manager)
        }

        private func handleMatched(_ device: IOHIDDevice) {
            guard !isCancelled else { return }
            if let current = activeDevice, CFEqual(current, device) {
                return
            }
            activeDevice = device
            onMatched?()
        }

        private func handleRemoved(_ device: IOHIDDevice) {
            guard !isCancelled else { return }
            guard let current = activeDevice, CFEqual(current, device) else {
                return
            }
            activeDevice = nil
            onRemoved?()
        }

        private func handleInputReport(
            reportID: UInt32,
            report: UnsafeMutablePointer<UInt8>,
            reportLength: CFIndex
        ) {
            guard !isCancelled, activeDevice != nil else { return }
            let count = max(0, reportLength)
            let slice = Array(UnsafeBufferPointer(start: report, count: count))
            onInputReport?(reportID, slice)
        }
    }

    private var queue: DispatchSerialQueue?
    private var session: ManagerSession?
    private var isStopped: Bool = true
    private var onMatched: (@Sendable () -> Void)?
    private var onRemoved: (@Sendable () -> Void)?
    private var onInputReport: (@Sendable (UInt32, [UInt8]) -> Void)?

    func start(
        onQueue queue: DispatchSerialQueue,
        onMatched: @escaping @Sendable () -> Void,
        onRemoved: @escaping @Sendable () -> Void,
        onInputReport: @escaping @Sendable (_ reportID: UInt32, _ bytes: [UInt8]) -> Void
    ) {
        guard session == nil else { return }
        self.isStopped = false
        self.queue = queue
        self.onMatched = onMatched
        self.onRemoved = onRemoved
        self.onInputReport = onInputReport
        let newSession = ManagerSession(
            queue: queue,
            onMatched: onMatched,
            onRemoved: onRemoved,
            onInputReport: onInputReport
        )
        self.session = newSession
        newSession.activate()
    }

    func stop() {
        isStopped = true
        session?.cancel()
        session = nil
        queue = nil
        onMatched = nil
        onRemoved = nil
        onInputReport = nil
    }

    func invalidateCurrentDevice() {
        let hadDevice = (session?.activeDevice != nil)
        session?.cancel()
        session = nil
        if hadDevice {
            onRemoved?()
        }
        guard let queue else { return }
        queue.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
            guard let self, !self.isStopped, self.session == nil,
                  let q = self.queue,
                  let onMatched = self.onMatched,
                  let onRemoved = self.onRemoved,
                  let onInputReport = self.onInputReport
            else { return }
            let newSession = ManagerSession(
                queue: q,
                onMatched: onMatched,
                onRemoved: onRemoved,
                onInputReport: onInputReport
            )
            self.session = newSession
            newSession.activate()
        }
    }

    func writeOutputReport(_ bytes: [UInt8]) -> IOReturn {
        guard let device = session?.activeDevice else {
            return kIOReturnNotAttached
        }
        // Hardware safety contract: only write 33-byte output report 0x01.
        guard bytes.count == ScreenBarProtocol.reportByteCount,
              bytes[0] == ScreenBarProtocol.outputReportID
        else {
            return kIOReturnBadArgument
        }
        return bytes.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return kIOReturnBadArgument }
            return IOHIDDeviceSetReport(
                device,
                kIOHIDReportTypeOutput,
                CFIndex(ScreenBarProtocol.outputReportID),
                base,
                buf.count
            )
        }
    }
}

/// Actor managing USB HID enumeration, hot-plug, serial command queue, coalescing, and polling
/// on a dedicated serial `DispatchQueue`.
public actor ScreenBarHIDClient {
    public struct TimingConfiguration: Sendable {
        public var ackTimeout: Duration
        public var postAutoDimmingAckTimeout: Duration
        public var minimumCommandSpacing: Duration
        /// How long after a control write unchanged status replies are still forwarded, before the
        /// current poll interval is added. Must cover the longest `LightStore` pending-target window
        /// (`3.5s` after Enter Auto Dimming) so a rejected or lost command is always corrected.
        public var statusForwardingWindow: Duration

        public init(
            ackTimeout: Duration = .milliseconds(200),
            postAutoDimmingAckTimeout: Duration = .milliseconds(3500),
            minimumCommandSpacing: Duration = .milliseconds(60),
            statusForwardingWindow: Duration = .seconds(4)
        ) {
            self.ackTimeout = ackTimeout
            self.postAutoDimmingAckTimeout = postAutoDimmingAckTimeout
            self.minimumCommandSpacing = minimumCommandSpacing
            self.statusForwardingWindow = statusForwardingWindow
        }
    }

    private struct PendingCommand {
        var command: ScreenBarCommand
        var waiters: [CheckedContinuation<CommandSendResult, Never>]
    }

    private struct InFlightCommand {
        let command: ScreenBarCommand
        let sentAt: ContinuousClock.Instant
        let timeoutTimer: DispatchSourceTimer
        var waiters: [CheckedContinuation<CommandSendResult, Never>]
    }

    private let hidQueue: DispatchSerialQueue
    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        hidQueue.asUnownedSerialExecutor()
    }

    private let backend: HIDTransportBackend
    private var timing: TimingConfiguration
    private var eventHandler: (@Sendable (ScreenBarHIDEvent) -> Void)?

    public private(set) var isConnected: Bool = false
    public private(set) var latestState: LightState?

    private var isStarted: Bool = false
    private var includeRawFrames: Bool = false
    private var isMatchSettled: Bool = false
    private var pendingQueue: [PendingCommand] = []
    private var inFlight: InFlightCommand?
    private var lastWriteInstant: ContinuousClock.Instant?
    private var lastControlWriteInstant: ContinuousClock.Instant?
    private var lastSentCommandByte: UInt8?
    private var matchSettleTimer: DispatchSourceTimer?
    private var spacingTimer: DispatchSourceTimer?
    private var pollTimer: DispatchSourceTimer?
    private var currentPollInterval: Duration?

    public init(timing: TimingConfiguration = TimingConfiguration()) {
        self.hidQueue = DispatchSerialQueue(
            label: "com.aix4u.iscreenbarcontrol.hid",
            qos: .userInitiated
        )
        self.backend = IOKitHIDTransportBackend()
        self.timing = timing
    }

    init(
        backend: HIDTransportBackend,
        timing: TimingConfiguration = TimingConfiguration()
    ) {
        self.hidQueue = DispatchSerialQueue(
            label: "com.aix4u.iscreenbarcontrol.hid.test",
            qos: .userInitiated
        )
        self.backend = backend
        self.timing = timing
    }

    public func start(eventHandler: (@Sendable (ScreenBarHIDEvent) -> Void)? = nil) {
        start(includeRawFrames: false, eventHandler: eventHandler)
    }

    public func start(
        includeRawFrames: Bool,
        eventHandler: (@Sendable (ScreenBarHIDEvent) -> Void)? = nil
    ) {
        self.includeRawFrames = includeRawFrames
        self.eventHandler = eventHandler
        guard !isStarted else { return }
        isStarted = true

        backend.start(
            onQueue: hidQueue,
            onMatched: { [weak self] in
                self?.assumeIsolated { isolated in
                    isolated.handleDeviceMatched()
                }
            },
            onRemoved: { [weak self] in
                self?.assumeIsolated { isolated in
                    isolated.handleDeviceRemoved()
                }
            },
            onInputReport: { [weak self] reportID, bytes in
                self?.assumeIsolated { isolated in
                    isolated.handleInputReport(reportID: reportID, bytes: bytes)
                }
            }
        )
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false
        isMatchSettled = false
        lastSentCommandByte = nil
        cancelMatchSettleTimer()
        cancelPollTimer()
        cancelSpacingTimer()
        finishInFlight(sent: false, acknowledged: false, succeeded: false)
        failAllPending()
        latestState = nil
        backend.stop()
        if isConnected {
            isConnected = false
            eventHandler?(.connectionChanged(false))
        }
    }

    public func updateTiming(_ newTiming: TimingConfiguration) {
        self.timing = newTiming
    }

    public func setPollingInterval(_ interval: Duration?) {
        guard currentPollInterval != interval else { return }
        currentPollInterval = interval
        reschedulePollTimer()
    }

    /// Marks the current handle stale after system wake so commands wait for fresh matching.
    public func handleSystemWake() {
        requeueUnacknowledgedFireAndForgetInFlight()
        finishInFlight(sent: false, acknowledged: false, succeeded: false)
        backend.invalidateCurrentDevice()
    }

    public func enqueue(_ command: ScreenBarCommand) {
        appendOrCoalesce(command: command, waiter: nil)
        pumpQueueIfReady()
    }

    public func enqueueBatch(_ commands: [ScreenBarCommand]) {
        for command in commands {
            appendOrCoalesce(command: command, waiter: nil)
        }
        pumpQueueIfReady()
    }

    public func send(_ command: ScreenBarCommand) async -> CommandSendResult {
        guard isConnected else {
            return CommandSendResult(sent: false, acknowledged: false, commandSucceeded: false)
        }
        return await withCheckedContinuation { continuation in
            appendOrCoalesce(command: command, waiter: continuation)
            pumpQueueIfReady()
        }
    }

    // MARK: - Internal Queue & State Machine (isolated to hidQueue)

    private func appendOrCoalesce(
        command: ScreenBarCommand,
        waiter: CheckedContinuation<CommandSendResult, Never>?
    ) {
        if let idx = pendingQueue.firstIndex(where: { $0.command.commandByte == command.commandByte }) {
            pendingQueue[idx].command = command
            if let waiter {
                pendingQueue[idx].waiters.append(waiter)
            }
        } else {
            pendingQueue.append(
                PendingCommand(
                    command: command,
                    waiters: waiter.map { [$0] } ?? []
                )
            )
        }
    }

    private func requeueFireAndForgetCommandIfNotSuperseded(_ command: ScreenBarCommand) {
        guard command != .queryStatus else { return }
        let alreadySuperseded = pendingQueue.contains { $0.command.commandByte == command.commandByte }
        if !alreadySuperseded {
            pendingQueue.insert(PendingCommand(command: command, waiters: []), at: 0)
        }
    }

    private func requeueUnacknowledgedFireAndForgetInFlight() {
        guard let current = inFlight, current.waiters.isEmpty else { return }
        requeueFireAndForgetCommandIfNotSuperseded(current.command)
    }

    private func prependQueryStatusIfNeeded() {
        if let idx = pendingQueue.firstIndex(where: { $0.command.commandByte == ScreenBarCommand.queryStatus.commandByte }) {
            let entry = pendingQueue.remove(at: idx)
            pendingQueue.insert(entry, at: 0)
        } else {
            pendingQueue.insert(PendingCommand(command: .queryStatus, waiters: []), at: 0)
        }
    }

    private func handleDeviceMatched() {
        let changed = !isConnected
        isConnected = true
        isMatchSettled = false
        if changed {
            eventHandler?(.connectionChanged(true))
        }
        // First action upon connection / reconnection is always a status query.
        // Defer pumping by 25ms past `IOHIDManagerActivate` so the device's input-report Mach channel
        // is fully active before the first `0x20` reply arrives.
        prependQueryStatusIfNeeded()
        reschedulePollTimer()
        scheduleMatchSettleTimer()
    }

    private func handleDeviceRemoved() {
        isMatchSettled = false
        lastSentCommandByte = nil
        cancelMatchSettleTimer()
        cancelSpacingTimer()
        cancelPollTimer()
        requeueUnacknowledgedFireAndForgetInFlight()
        finishInFlight(sent: true, acknowledged: false, succeeded: false)

        // Fire-and-forget queued commands are held until the device matches again,
        // while any direct `send()` callers awaiting an immediate result are released cleanly.
        let disconnectedResult = CommandSendResult(sent: false, acknowledged: false, commandSucceeded: false)
        var retainedQueue: [PendingCommand] = []
        retainedQueue.reserveCapacity(pendingQueue.count)
        for var entry in pendingQueue {
            if entry.waiters.isEmpty {
                retainedQueue.append(entry)
            } else {
                let waiters = entry.waiters
                entry.waiters.removeAll()
                for waiter in waiters {
                    waiter.resume(returning: disconnectedResult)
                }
            }
        }
        pendingQueue = retainedQueue

        if isConnected {
            isConnected = false
            latestState = nil
            eventHandler?(.connectionChanged(false))
        }
    }

    private func handleInputReport(reportID: UInt32, bytes: [UInt8]) {
        let decoded = ScreenBarProtocol.decode(bytes)
        if includeRawFrames {
            eventHandler?(.frameReceived(rawBytes: bytes, decoded: decoded, reportID: reportID))
        }

        guard let decoded else { return }

        if case let .status(state) = decoded {
            let stateChanged = (latestState != state)
            latestState = state
            let withinReconciliationWindow: Bool
            if let lastControl = lastControlWriteInstant {
                // The window must outlast the pending-target window by one full poll period:
                // a read-back that arrives while the target is still pending is ignored by
                // `LightStore`, and the next poll is the one that corrects the UI. A fixed window
                // no longer than the poll interval can miss that poll and leave the UI stale.
                let forwardingWindow = timing.statusForwardingWindow
                    + (currentPollInterval ?? .zero)
                    + Self.pollLeeway(for: currentPollInterval ?? .zero)
                withinReconciliationWindow = (ContinuousClock.now - lastControl) < forwardingWindow
            } else {
                withinReconciliationWindow = false
            }
            if stateChanged || withinReconciliationWindow {
                eventHandler?(.statusReceived(state))
            }
        }

        if let current = inFlight, current.command.commandByte == decoded.commandEcho {
            let rtt = ContinuousClock.now - current.sentAt
            finishInFlight(
                sent: true,
                acknowledged: true,
                succeeded: decoded.succeeded,
                roundTripDuration: rtt
            )
            pumpQueueIfReady()
        }
    }

    private func pumpQueueIfReady() {
        guard isConnected, isMatchSettled, inFlight == nil, !pendingQueue.isEmpty else {
            return
        }

        let now = ContinuousClock.now
        if let lastWrite = lastWriteInstant {
            let elapsed = now - lastWrite
            if elapsed < timing.minimumCommandSpacing {
                scheduleSpacingTimer(after: timing.minimumCommandSpacing - elapsed)
                return
            }
        }

        cancelSpacingTimer()
        let next = pendingQueue.removeFirst()
        let reportBytes = ScreenBarProtocol.encode(next.command)
        let writeStatus = backend.writeOutputReport(reportBytes)

        guard writeStatus == kIOReturnSuccess else {
            if next.waiters.isEmpty {
                requeueFireAndForgetCommandIfNotSuperseded(next.command)
            } else {
                let failedResult = CommandSendResult(sent: false, acknowledged: false, commandSucceeded: false)
                for waiter in next.waiters {
                    waiter.resume(returning: failedResult)
                }
            }
            backend.invalidateCurrentDevice()
            return
        }

        let sentInstant = ContinuousClock.now
        lastWriteInstant = sentInstant
        if next.command != .queryStatus {
            lastControlWriteInstant = sentInstant
        }
        let effectiveAckTimeout = (lastSentCommandByte == ScreenBarCommand.enterAutoDimming.commandByte)
            ? timing.postAutoDimmingAckTimeout
            : timing.ackTimeout
        lastSentCommandByte = next.command.commandByte

        let timer = DispatchSource.makeTimerSource(queue: hidQueue)
        let timeoutNs = max(1, effectiveAckTimeout.clampedNanoseconds)
        timer.schedule(
            deadline: .now() + .nanoseconds(timeoutNs),
            leeway: .milliseconds(2)
        )
        timer.setEventHandler { [weak self] in
            self?.assumeIsolated { isolated in
                isolated.handleAckTimeout()
            }
        }
        inFlight = InFlightCommand(
            command: next.command,
            sentAt: sentInstant,
            timeoutTimer: timer,
            waiters: next.waiters
        )
        timer.resume()
    }

    private func handleAckTimeout() {
        guard inFlight != nil else { return }
        finishInFlight(sent: true, acknowledged: false, succeeded: false)
        pumpQueueIfReady()
    }

    private func finishInFlight(
        sent: Bool,
        acknowledged: Bool,
        succeeded: Bool,
        roundTripDuration: Duration? = nil
    ) {
        guard let current = inFlight else { return }
        current.timeoutTimer.setEventHandler {}
        current.timeoutTimer.cancel()
        inFlight = nil
        let result = CommandSendResult(
            sent: sent,
            acknowledged: acknowledged,
            commandSucceeded: succeeded,
            roundTripDuration: roundTripDuration
        )
        for waiter in current.waiters {
            waiter.resume(returning: result)
        }
    }

    private func failAllPending() {
        let waiters = pendingQueue.flatMap(\.waiters)
        pendingQueue.removeAll()
        let result = CommandSendResult(sent: false, acknowledged: false, commandSucceeded: false)
        for waiter in waiters {
            waiter.resume(returning: result)
        }
    }

    private func scheduleMatchSettleTimer() {
        cancelMatchSettleTimer()
        let timer = DispatchSource.makeTimerSource(queue: hidQueue)
        timer.schedule(deadline: .now() + .milliseconds(25), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            self?.assumeIsolated { isolated in
                isolated.cancelMatchSettleTimer()
                guard isolated.isConnected else { return }
                isolated.isMatchSettled = true
                isolated.pumpQueueIfReady()
            }
        }
        matchSettleTimer = timer
        timer.resume()
    }

    private func cancelMatchSettleTimer() {
        guard let timer = matchSettleTimer else { return }
        timer.setEventHandler {}
        timer.cancel()
        matchSettleTimer = nil
    }

    private func scheduleSpacingTimer(after delay: Duration) {
        guard spacingTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: hidQueue)
        let delayNs = max(1, delay.clampedNanoseconds)
        timer.schedule(
            deadline: .now() + .nanoseconds(delayNs),
            leeway: .milliseconds(1)
        )
        timer.setEventHandler { [weak self] in
            self?.assumeIsolated { isolated in
                isolated.cancelSpacingTimer()
                isolated.pumpQueueIfReady()
            }
        }
        spacingTimer = timer
        timer.resume()
    }

    private func cancelSpacingTimer() {
        guard let timer = spacingTimer else { return }
        timer.setEventHandler {}
        timer.cancel()
        spacingTimer = nil
    }

    private func reschedulePollTimer() {
        cancelPollTimer()
        guard isConnected, let interval = currentPollInterval else { return }
        let timer = DispatchSource.makeTimerSource(queue: hidQueue)
        let intervalNs = max(1, interval.clampedNanoseconds)
        // Use >=10% leeway (500ms on 4s background poll) so the macOS kernel coalesces wakeups.
        let leeway = DispatchTimeInterval.nanoseconds(Self.pollLeeway(for: interval).clampedNanoseconds)
        timer.schedule(
            deadline: .now() + .nanoseconds(intervalNs),
            repeating: .nanoseconds(intervalNs),
            leeway: leeway
        )
        timer.setEventHandler { [weak self] in
            self?.assumeIsolated { isolated in
                if isolated.inFlight == nil {
                    isolated.enqueue(.queryStatus)
                }
            }
        }
        pollTimer = timer
        timer.resume()
    }

    private static func pollLeeway(for interval: Duration) -> Duration {
        (interval >= .seconds(2)) ? .milliseconds(500) : .milliseconds(100)
    }

    private func cancelPollTimer() {
        guard let timer = pollTimer else { return }
        timer.setEventHandler {}
        timer.cancel()
        pollTimer = nil
    }
}
