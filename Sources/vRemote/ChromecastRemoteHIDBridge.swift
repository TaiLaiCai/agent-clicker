import Foundation
import IOKit.hid
import IOKit.hidsystem

private func chromecastRemoteMatched(
    context: UnsafeMutableRawPointer?,
    result: IOReturn,
    sender: UnsafeMutableRawPointer?,
    device: IOHIDDevice
) {
    guard let context else { return }
    Unmanaged<ChromecastRemoteHIDBridge>
        .fromOpaque(context)
        .takeUnretainedValue()
        .deviceDidMatch(result: result, device: device)
}

private func chromecastRemoteRemoved(
    context: UnsafeMutableRawPointer?,
    result: IOReturn,
    sender: UnsafeMutableRawPointer?,
    device: IOHIDDevice
) {
    guard let context else { return }
    Unmanaged<ChromecastRemoteHIDBridge>
        .fromOpaque(context)
        .takeUnretainedValue()
        .deviceDidRemove(device)
}

private func chromecastRemoteInputReport(
    context: UnsafeMutableRawPointer?,
    result: IOReturn,
    sender: UnsafeMutableRawPointer?,
    type: IOHIDReportType,
    reportID: UInt32,
    report: UnsafeMutablePointer<UInt8>,
    reportLength: CFIndex
) {
    guard let context, result == kIOReturnSuccess, reportLength > 0 else {
        return
    }
    Unmanaged<ChromecastRemoteHIDBridge>
        .fromOpaque(context)
        .takeUnretainedValue()
        .handleReport(
            reportID: reportID,
            data: Data(bytes: report, count: reportLength)
        )
}

// Report 1 contains two consumer selectors. The input-value callback exposes
// those same selectors as independent usage changes from the HID descriptor.
struct ChromecastButtonState {
    private(set) var pressed: [UInt8] = []

    mutating func update(_ buttons: [UInt8], emit: (UInt8, Bool) -> Void) {
        var next: [UInt8] = []
        for button in buttons where button > 0 && button <= 17 && !next.contains(button) {
            next.append(button)
        }
        let previous = pressed
        pressed = next
        for button in previous where !next.contains(button) { emit(button, false) }
        for button in next where !previous.contains(button) { emit(button, true) }
    }

    mutating func report(id: UInt32, bytes: Data, emit: (UInt8, Bool) -> Void) {
        guard id == 1 else { return }
        if bytes.count == 3 && bytes.first == 1 {
            update(Array(bytes.dropFirst()), emit: emit)
        } else if bytes.count == 2 {
            update(Array(bytes), emit: emit)
        }
    }

    mutating func element(usage: UInt32, down: Bool, emit: (UInt8, Bool) -> Void) {
        // Consumer usages in the device's logical selector order (1 ... 17).
        let usages: [UInt32] = [0x19e, 0xcd, 0x42, 0x43, 0x44, 0x45, 0x41, 0xe2,
                                0x221, 0x223, 0x224, 0xe9, 0xea, 0x77, 0x78, 0x79, 0x89]
        guard let index = usages.firstIndex(of: usage) else { return }
        let button = UInt8(index + 1)
        let next = down ? pressed + [button] : pressed.filter { $0 != button }
        update(next, emit: emit)
    }
}

private func chromecastRemoteInputValue(context: UnsafeMutableRawPointer?, result: IOReturn,
                                      sender: UnsafeMutableRawPointer?, value: IOHIDValue) {
    guard let context, result == kIOReturnSuccess else { return }
    let element = IOHIDValueGetElement(value)
    guard IOHIDElementGetReportID(element) == 1, IOHIDElementGetUsagePage(element) == 12,
          IOHIDElementGetReportSize(element) == 1 || IOHIDElementGetReportSize(element) == 8 else { return }
    let number = IOHIDValueGetIntegerValue(value)
    guard number == 0 || number == 1 else { return }
    Unmanaged<ChromecastRemoteHIDBridge>.fromOpaque(context).takeUnretainedValue()
        .handleValue(usage: IOHIDElementGetUsage(element), down: number == 1)
}

/// Connection monitor for the Google Chromecast Remote HID interface.
///
/// Its voice key does not expose a dependable HID key-down usage on macOS;
/// voice gestures are therefore handled by the remote's ATVV control stream.
final class ChromecastRemoteHIDBridge {
    static let vendorID = 0x18D1
    static let productID = 0x9450

    var onConnectionChanged: ((Bool) -> Void)?

    private var manager: IOHIDManager?
    private var activeDevice: IOHIDDevice?
    private var remappingEnabled = RemoteMappingStore.shared.isEnabled(.chromecast)
    private var reportBuffer: UnsafeMutablePointer<UInt8>?
    private var reportSize = 0
    private var sampleCount = 0
    private var buttonState = ChromecastButtonState()

    func start() {
        stop()
        let manager = IOHIDManagerCreate(
            kCFAllocatorDefault,
            IOOptionBits(kIOHIDOptionsTypeNone)
        )
        IOHIDManagerSetDeviceMatching(
            manager,
            [
                kIOHIDVendorIDKey: Self.vendorID,
                kIOHIDProductIDKey: Self.productID,
            ] as CFDictionary
        )

        let access = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        print("[CAST-HID] input monitoring: \(access.rawValue) (0 granted, 1 denied, 2 undetermined)")
        if remappingEnabled && access == kIOHIDAccessTypeUnknown {
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        }

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(
            manager,
            chromecastRemoteMatched,
            context
        )
        IOHIDManagerRegisterDeviceRemovalCallback(
            manager,
            chromecastRemoteRemoved,
            context
        )
        IOHIDManagerRegisterInputValueCallback(manager, chromecastRemoteInputValue, context)
        IOHIDManagerScheduleWithRunLoop(
            manager,
            CFRunLoopGetMain(),
            CFRunLoopMode.commonModes.rawValue
        )
        // Open the manager exclusively, not just one IOHIDDevice returned by
        // the match callback. The remote exposes more than one HID
        // collection; seizing only the first collection still lets its media
        // usage reach macOS (for example Select can launch Apple Music).
        let openOptions = remappingEnabled
            ? IOOptionBits(kIOHIDOptionsTypeSeizeDevice)
            : IOOptionBits(kIOHIDOptionsTypeNone)
        let result = IOHIDManagerOpen(manager, openOptions)
        guard result == kIOReturnSuccess else {
            print(
                "[CAST-HID] manager open failed: " +
                String(format: "0x%08X", UInt32(bitPattern: result))
            )
            IOHIDManagerUnscheduleFromRunLoop(
                manager,
                CFRunLoopGetMain(),
                CFRunLoopMode.commonModes.rawValue
            )
            return
        }
        self.manager = manager
        print("[CAST-HID] waiting for Chromecast Remote")
    }

    private func detachReader() {
        if let device = activeDevice, let buffer = reportBuffer {
            IOHIDDeviceRegisterInputReportCallback(device, buffer, reportSize, nil, nil)
            buffer.deallocate()
        }
        reportBuffer = nil
        gestureStarts.removeAll()
        setReading(false)
        resetShortReport()
        activeDevice = nil
        buttonState.update([], emit: emit)
    }

    func stop() {
        detachReader()
        onConnectionChanged?(false)

        guard let manager else { return }
        IOHIDManagerUnscheduleFromRunLoop(
            manager,
            CFRunLoopGetMain(),
            CFRunLoopMode.commonModes.rawValue
        )
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = nil
    }

    func setRemappingEnabled(_ enabled: Bool) {
        guard remappingEnabled != enabled else { return }
        stop()
        remappingEnabled = enabled
        start()
    }

    fileprivate func deviceDidMatch(
        result: IOReturn,
        device: IOHIDDevice
    ) {
        guard result == kIOReturnSuccess, activeDevice == nil else { return }
        // IOHIDManagerOpen already opened every current and future matching
        // HID collection with the requested access mode.
        reportSize = max(1, (IOHIDDeviceGetProperty(device, kIOHIDMaxInputReportSizeKey as CFString) as? NSNumber)?.intValue ?? 16)
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: reportSize)
        activeDevice = device
        reportBuffer = buffer
        sampleCount = 0
        IOHIDDeviceRegisterInputReportCallback(device, buffer, reportSize, chromecastRemoteInputReport, Unmanaged.passUnretained(self).toOpaque())
        print("[CAST-HID] device report reader ready, size=\(reportSize)")
        onConnectionChanged?(true)
        print(
            "[CAST-HID] connected VID=0x18d1 PID=0x9450 " +
            "mode=\(remappingEnabled ? "remap" : "observe")"
        )
    }

    fileprivate func deviceDidRemove(_ device: IOHIDDevice) {
        guard let activeDevice, CFEqual(activeDevice, device) else { return }
        detachReader()
        onConnectionChanged?(false)
        print("[CAST-HID] disconnected")
    }

    fileprivate func handleReport(reportID: UInt32, data: Data) {
        if sampleCount < 12 {
            sampleCount += 1
            print("[CAST-HID] report id=\(reportID) bytes=\(Array(data.prefix(8)))")
        }
        buttonState.report(id: reportID, bytes: data, emit: emit)
    }

    fileprivate func handleValue(usage: UInt32, down: Bool) {
        buttonState.element(usage: usage, down: down, emit: emit)
    }

    private var releaseTimeout: DispatchWorkItem?
    func handleShortReport(_ button: UInt8, at eventTime: TimeInterval) {
        guard remappingEnabled, activeDevice != nil else { return }
        releaseTimeout?.cancel()
        releaseTimeout = nil
        buttonState.update(button == 0 ? [] : [button]) { key, down in self.emit(key, down, at: eventTime) }
        guard button != 0 else { return }
        // A lost or ambiguous release must never leave a synthetic key down.
        let release = DispatchWorkItem { [weak self] in self?.resetShortReport() }
        releaseTimeout = release
        let timeout: TimeInterval = hasGesture(button) ? 30 : 2
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: release)
    }

    func resetShortReport() {
        guard let release = releaseTimeout else { return }
        release.cancel()
        gestureStarts.removeAll()
        releaseTimeout = nil
        buttonState.update([], emit: emit)
    }

    private var gestureStarts: [UInt8: TimeInterval] = [:]
    private var reading = false
    var onReadingChanged: ((Bool) -> Void)?
    private let gesturesEnabled = UserDefaults.standard.bool(forKey: "chromecastAgentGestures")

    private func setReading(_ enabled: Bool) {
        guard reading != enabled else { return }
        reading = enabled
        onReadingChanged?(enabled)
    }

    private func hasGesture(_ button: UInt8) -> Bool {
        gesturesEnabled && [5, 6, 7, 8, 11].contains(button)
    }

    private var scrollKeys: Set<UInt8> = []
    private func emit(_ button: UInt8, _ down: Bool) {
        emit(button, down, at: ProcessInfo.processInfo.systemUptime)
    }

    private func emit(_ button: UInt8, _ down: Bool, at now: TimeInterval) {
        let id = String(format: "%02X", button)
        if !down, scrollKeys.remove(button) != nil { return }
        if reading && down && (button == 3 || button == 4) {
            scrollKeys.insert(button)
            RemoteReading.scroll(up: button == 3)
            return
        }
        guard remappingEnabled, hasGesture(button) else {
            apply(buttonID: id, isDown: down)
            return
        }
        if down {
            gestureStarts[button] = now
            return
        }
        // Forced cleanup removes pending starts before releasing HID state.
        guard let start = gestureStarts.removeValue(forKey: button) else { return }
        if reading && button == 7 {
            setReading(false)
        } else if now - start < 0.45 {
            apply(buttonID: id, isDown: true)
            apply(buttonID: id, isDown: false)
        } else {
            switch button {
            case 5:
                RemoteMappingTarget.commandV.post(isDown: true)
                RemoteMappingTarget.commandV.post(isDown: false)
            case 6: RemoteReading.copyReply()
            case 7: setReading(true)
            case 8: RemoteMappingTarget.mute.post(isDown: true)
            case 11:
                RemoteMappingTarget.escape.post(isDown: true)
                RemoteMappingTarget.escape.post(isDown: false)
            default: return
            }
            print("[CAST-HOLD] button=" + id)
        }
    }

    private func apply(buttonID: String, isDown: Bool) {
        guard remappingEnabled,
              let button = RemoteProfiles.chromecastButtons.first(
                where: { $0.id == buttonID }
              )
        else { return }
        let store = RemoteMappingStore.shared
        store.post(button: button, remote: .chromecast, isDown: isDown)
        print(
            "[CAST-MAP] \(button.title) " +
            "\(isDown ? "DOWN" : "UP") -> " +
            store.targetTitle(for: button, remote: .chromecast)
        )
    }
}
