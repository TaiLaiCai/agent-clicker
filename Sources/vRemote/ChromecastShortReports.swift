import Foundation
import Darwin

/// The 22.2 remote advertises two selectors but sends only one for a single
/// press or release. BTLEServer logs that byte before rejecting the report.
struct ChromecastReportMatcher {
    let peripheral: UUID
    private var pending: [(tick: UInt64, target: Bool)] = []
    private var contestedUntil: UInt64 = 0
    private let window: UInt64

    init(peripheral: UUID) {
        self.peripheral = peripheral
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        window = 100_000_000 * UInt64(info.denom) / UInt64(info.numer)
    }

    mutating func button(message: String, tick: UInt64) -> UInt8? {
        let oldest = tick - min(tick, window)
        pending.removeAll { $0.tick < oldest }
        if message.hasPrefix("Dispatching GATT") {
            let target = message.localizedCaseInsensitiveContains(peripheral.uuidString)
            if pending.contains(where: { $0.target != target }) { contestedUntil = tick + window }
            pending.append((tick, target))
            return nil
        }
        guard message.hasPrefix("Updated input report"), !pending.isEmpty else { return nil }
        let source = pending.removeFirst()
        guard source.target, tick >= source.tick, tick > contestedUntil,
              pending.allSatisfy({ $0.target }),
              message.hasPrefix("Updated input report for ID #1: {length = 1, bytes = 0x"),
              message.hasSuffix("}") else { return nil }
        let hex = message.dropLast().suffix(2)
        guard let button = UInt8(hex, radix: 16), button <= 17 else { return nil }
        return button
    }
}

final class ChromecastShortReports {
    private var process: Process?
    private var device: UUID?
    var onButton: ((UInt8, TimeInterval) -> Void)?
    var onReset: (() -> Void)?

    func connect(_ peripheral: UUID?) {
        guard device != peripheral else { return }
        device = peripheral
        let old = process
        process = nil
        if old?.isRunning == true { old?.terminate() }
        onReset?()
        guard let peripheral else { return }
        start(peripheral)
    }

    private func start(_ peripheral: UUID) {
        let pipe = Pipe()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        let filter = """
        subsystem == "com.apple.bluetooth" AND ((process == "bluetoothd" AND eventMessage BEGINSWITH "Dispatching GATT" AND eventMessage CONTAINS "BTLEServer") OR (process == "BTLEServer" AND eventMessage BEGINSWITH "Updated input report"))
        """
        task.arguments = ["stream", "--style", "ndjson", "--level", "debug", "--predicate", filter]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch {
            print("[CAST-SHORT] could not start Bluetooth report reader")
            return
        }
        process = task
        print("[CAST-SHORT] listening for connected Chromecast short reports")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var matcher = ChromecastReportMatcher(peripheral: peripheral)
            var clock = mach_timebase_info_data_t()
            mach_timebase_info(&clock)
            let secondsPerTick = Double(clock.numer) / Double(clock.denom) / 1_000_000_000
            var buffer = Data()
            let reader = pipe.fileHandleForReading
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let end = buffer.firstIndex(of: 10) {
                    let line = buffer[..<end]
                    defer { buffer.removeSubrange(...end) }
                    guard let row = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                          let message = row["eventMessage"] as? String,
                          let tick = row["machTimestamp"] as? NSNumber,
                          let button = matcher.button(message: message, tick: tick.uint64Value) else { continue }
                    let eventTime = Double(tick.uint64Value) * secondsPerTick
                    DispatchQueue.main.async { [weak self] in
                        guard self?.process === task else { return }
                        self?.onButton?(button, eventTime)
                    }
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.process === task else { return }
                self.onReset?()
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    guard let self, self.process === task, self.device == peripheral else { return }
                    self.start(peripheral)
                }
            }
        }
    }
}
