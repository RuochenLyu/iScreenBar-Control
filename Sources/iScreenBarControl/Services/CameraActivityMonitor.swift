import CoreMediaIO
import Dispatch
import Foundation

@MainActor
public protocol CameraActivityMonitoring: AnyObject {
    var isCameraActive: Bool { get }
    func start(onChange: @escaping @MainActor (Bool) -> Void)
    func stop()
}

/// Pure debounce filter (`1.5s` start, `4.0s` stop) used by `CameraActivityMonitor`.
/// Separated from `CoreMediaIO` hardware calls so blip filtering can be deterministically unit-tested.
final class CameraActivityDebouncer: @unchecked Sendable {
    private let queue: DispatchQueue
    private let startDelay: Duration
    private let stopDelay: Duration
    private let onDebouncedChange: @Sendable (Bool) -> Void

    private var rawRunning: Bool = false
    private var debouncedActive: Bool = false
    private var pendingTimer: DispatchSourceTimer?

    init(
        queue: DispatchQueue,
        startDelay: Duration = .milliseconds(1500),
        stopDelay: Duration = .milliseconds(4000),
        onDebouncedChange: @escaping @Sendable (Bool) -> Void
    ) {
        self.queue = queue
        self.startDelay = startDelay
        self.stopDelay = stopDelay
        self.onDebouncedChange = onDebouncedChange
    }

    func updateRawRunning(_ isRunning: Bool) {
        guard isRunning != rawRunning else { return }
        rawRunning = isRunning
        cancelTimer()

        guard isRunning != debouncedActive else { return }

        let delayNs = (isRunning ? startDelay : stopDelay).clampedNanoseconds
        if delayNs <= 0 {
            debouncedActive = isRunning
            onDebouncedChange(isRunning)
            return
        }

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .nanoseconds(delayNs), leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.cancelTimer()
            guard self.rawRunning != self.debouncedActive else { return }
            self.debouncedActive = self.rawRunning
            self.onDebouncedChange(self.debouncedActive)
        }
        pendingTimer = timer
        timer.resume()
    }

    func reset() {
        cancelTimer()
        rawRunning = false
        debouncedActive = false
    }

    private func cancelTimer() {
        pendingTimer?.setEventHandler {}
        pendingTimer?.cancel()
        pendingTimer = nil
    }
}

/// Monitors physical camera activity via `CoreMediaIO` property listeners without triggering
/// macOS camera permission prompts.
@MainActor
public final class CameraActivityMonitor: CameraActivityMonitoring {
    /// `kIOAudioDeviceTransportTypeVirtual` (`'virt'`).
    private nonisolated static let transportTypeVirtual: UInt32 = 0x76697274

    public private(set) var isCameraActive: Bool = false

    private let listenerQueue = DispatchQueue(
        label: "com.aix4u.iscreenbarcontrol.camera",
        qos: .utility
    )
    private let startDelay: Duration
    private let stopDelay: Duration

    private var worker: CMIOListenerWorker?
    private var onChange: (@MainActor (Bool) -> Void)?
    private var listenerGeneration: UInt64 = 0

    public init(
        startDelay: Duration = .milliseconds(1500),
        stopDelay: Duration = .milliseconds(4000)
    ) {
        self.startDelay = startDelay
        self.stopDelay = stopDelay
    }

    public func start(onChange: @escaping @MainActor (Bool) -> Void) {
        stop()
        listenerGeneration &+= 1
        let activeGeneration = listenerGeneration
        self.onChange = onChange

        let newWorker = CMIOListenerWorker(
            queue: listenerQueue,
            startDelay: startDelay,
            stopDelay: stopDelay
        ) { [weak self] active in
            Task { @MainActor [weak self] in
                guard let self,
                      self.listenerGeneration == activeGeneration,
                      self.isCameraActive != active
                else { return }
                self.isCameraActive = active
                self.onChange?(active)
            }
        }
        self.worker = newWorker
        newWorker.start()
    }

    public func stop() {
        listenerGeneration &+= 1
        worker?.stop()
        worker = nil
        isCameraActive = false
        onChange = nil
    }

    // MARK: - Queue-Isolated CoreMediaIO Listener Worker

    private final class CMIOListenerWorker: @unchecked Sendable {
        private let queue: DispatchQueue
        private let debouncer: CameraActivityDebouncer

        private var isStopped: Bool = false
        private var systemListenerBlock: CMIOObjectPropertyListenerBlock?
        private var deviceListeners: [CMIODeviceID: CMIOObjectPropertyListenerBlock] = [:]

        init(
            queue: DispatchQueue,
            startDelay: Duration,
            stopDelay: Duration,
            onDebouncedChange: @escaping @Sendable (Bool) -> Void
        ) {
            self.queue = queue
            self.debouncer = CameraActivityDebouncer(
                queue: queue,
                startDelay: startDelay,
                stopDelay: stopDelay,
                onDebouncedChange: onDebouncedChange
            )
        }

        func start() {
            queue.async { [weak self] in
                self?.startOnQueue()
            }
        }

        func stop() {
            // Retain `self` across the async hop so `stopOnQueue()` always unregisters all CMIO blocks
            // before `CMIOListenerWorker` deallocates.
            queue.async {
                self.stopOnQueue()
            }
        }

        private func startOnQueue() {
            guard !isStopped else { return }

            var devicesAddr = Self.devicesPropertyAddress
            let block: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.syncDeviceListenersAndEvaluate()
            }
            let status = CMIOObjectAddPropertyListenerBlock(
                CMIOObjectID(kCMIOObjectSystemObject),
                &devicesAddr,
                queue,
                block
            )
            if status == OSStatus(kCMIOHardwareNoError) {
                systemListenerBlock = block
            }

            syncDeviceListenersAndEvaluate()
        }

        private func stopOnQueue() {
            guard !isStopped else { return }
            isStopped = true
            debouncer.reset()

            if let sysBlock = systemListenerBlock {
                var devicesAddr = Self.devicesPropertyAddress
                _ = CMIOObjectRemovePropertyListenerBlock(
                    CMIOObjectID(kCMIOObjectSystemObject),
                    &devicesAddr,
                    queue,
                    sysBlock
                )
                systemListenerBlock = nil
            }

            var runningAddr = Self.isRunningPropertyAddress
            for (deviceID, listener) in deviceListeners {
                _ = CMIOObjectRemovePropertyListenerBlock(deviceID, &runningAddr, queue, listener)
            }
            deviceListeners.removeAll()
        }

        private func syncDeviceListenersAndEvaluate() {
            guard !isStopped else { return }

            let physicalDevices = Set(Self.enumeratePhysicalCameraDeviceIDs())

            var runningAddr = Self.isRunningPropertyAddress
            for existingID in Array(deviceListeners.keys) where !physicalDevices.contains(existingID) {
                if let block = deviceListeners.removeValue(forKey: existingID) {
                    _ = CMIOObjectRemovePropertyListenerBlock(existingID, &runningAddr, queue, block)
                }
            }

            for deviceID in physicalDevices where deviceListeners[deviceID] == nil {
                var addr = Self.isRunningPropertyAddress
                guard CMIOObjectHasProperty(deviceID, &addr) else { continue }
                let block: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in
                    self?.evaluateRunningState()
                }
                let status = CMIOObjectAddPropertyListenerBlock(deviceID, &addr, queue, block)
                if status == OSStatus(kCMIOHardwareNoError) {
                    deviceListeners[deviceID] = block
                }
            }

            evaluateRunningState()
        }

        private func evaluateRunningState() {
            guard !isStopped else { return }
            let anyRunning = deviceListeners.keys.contains { Self.isDeviceRunningSomewhere($0) }
            debouncer.updateRawRunning(anyRunning)
        }

        // MARK: - CoreMediaIO Property Queries

        private static var devicesPropertyAddress: CMIOObjectPropertyAddress {
            CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
            )
        }

        private static var isRunningPropertyAddress: CMIOObjectPropertyAddress {
            CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
            )
        }

        private static func enumeratePhysicalCameraDeviceIDs() -> [CMIODeviceID] {
            var addr = devicesPropertyAddress
            var dataSize: UInt32 = 0
            let sizeStatus = CMIOObjectGetPropertyDataSize(
                CMIOObjectID(kCMIOObjectSystemObject),
                &addr,
                0,
                nil,
                &dataSize
            )
            guard sizeStatus == OSStatus(kCMIOHardwareNoError), dataSize >= MemoryLayout<CMIODeviceID>.size else {
                return []
            }

            let count = Int(dataSize) / MemoryLayout<CMIODeviceID>.size
            var deviceIDs = [CMIODeviceID](repeating: 0, count: count)
            var dataUsed: UInt32 = 0
            let readStatus = deviceIDs.withUnsafeMutableBytes { rawBuf -> OSStatus in
                guard let base = rawBuf.baseAddress else { return OSStatus(kCMIOHardwareUnspecifiedError) }
                return CMIOObjectGetPropertyData(
                    CMIOObjectID(kCMIOObjectSystemObject),
                    &addr,
                    0,
                    nil,
                    dataSize,
                    &dataUsed,
                    base
                )
            }
            guard readStatus == OSStatus(kCMIOHardwareNoError) else { return [] }

            let validCount = Int(dataUsed) / MemoryLayout<CMIODeviceID>.size
            return deviceIDs.prefix(validCount).filter { isPhysicalInputCamera($0) }
        }

        private static func isPhysicalInputCamera(_ deviceID: CMIODeviceID) -> Bool {
            var streamsAddr = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyStreams),
                mScope: CMIOObjectPropertyScope(kCMIODevicePropertyScopeInput),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
            )
            var streamsSize: UInt32 = 0
            if CMIOObjectHasProperty(deviceID, &streamsAddr) {
                let st = CMIOObjectGetPropertyDataSize(deviceID, &streamsAddr, 0, nil, &streamsSize)
                if st != OSStatus(kCMIOHardwareNoError) || streamsSize < MemoryLayout<CMIOStreamID>.size {
                    return false
                }
            }

            var transportAddr = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyTransportType),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
            )
            if CMIOObjectHasProperty(deviceID, &transportAddr) {
                var transportType: UInt32 = 0
                var used: UInt32 = 0
                let st = CMIOObjectGetPropertyData(
                    deviceID,
                    &transportAddr,
                    0,
                    nil,
                    UInt32(MemoryLayout<UInt32>.size),
                    &used,
                    &transportType
                )
                if st == OSStatus(kCMIOHardwareNoError) {
                    if transportType == CameraActivityMonitor.transportTypeVirtual || transportType == 0 {
                        return false
                    }
                }
            }

            if let name = deviceName(deviceID), name.localizedCaseInsensitiveContains("virtual") {
                return false
            }

            return true
        }

        private static func deviceName(_ deviceID: CMIODeviceID) -> String? {
            var nameAddr = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIOObjectPropertyName),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
            )
            guard CMIOObjectHasProperty(deviceID, &nameAddr) else { return nil }
            var unmanagedName: Unmanaged<CFString>?
            var used: UInt32 = 0
            let status = withUnsafeMutablePointer(to: &unmanagedName) { ptr in
                CMIOObjectGetPropertyData(
                    deviceID,
                    &nameAddr,
                    0,
                    nil,
                    UInt32(MemoryLayout<Unmanaged<CFString>?>.size),
                    &used,
                    ptr
                )
            }
            // Always balance any +1 CFString written into `unmanagedName` before checking status.
            let retainedString = unmanagedName?.takeRetainedValue() as String?
            guard status == OSStatus(kCMIOHardwareNoError) else { return nil }
            return retainedString
        }

        private static func isDeviceRunningSomewhere(_ deviceID: CMIODeviceID) -> Bool {
            var addr = isRunningPropertyAddress
            guard CMIOObjectHasProperty(deviceID, &addr) else { return false }
            var running: UInt32 = 0
            var used: UInt32 = 0
            let status = CMIOObjectGetPropertyData(
                deviceID,
                &addr,
                0,
                nil,
                UInt32(MemoryLayout<UInt32>.size),
                &used,
                &running
            )
            return status == OSStatus(kCMIOHardwareNoError) && running != 0
        }
    }
}
