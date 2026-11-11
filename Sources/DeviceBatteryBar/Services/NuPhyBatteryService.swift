import Foundation
import CoreBluetooth
import IOKit

/// Reads NuPhy Node75 LP state.
///
/// Priority (all read-only; NEVER vendor-HID writes):
///   1. CoreBluetooth Battery Service (0x180F / 0x2A19) → 蓝牙 + percent
///   2. USB presence (IOKit enumeration only)
///        - 0x19F5:0x2620 → 2.4G (online only, battery unknown)
///        - 0x19F5:0x1030 → wired   (battery unknown)
///        - 0x19F5:0x1020 → upgrader mode (warning)
///   3. none → 无设备
///
/// BLE design notes (do not regress):
///   * ONE `CBCentralManager` lives for the whole app run. The previous version
///     built a fresh manager per poll, which CB reports as a brand-new client, so
///     the peripheral came back `state == .disconnected` every single poll and the
///     app re-`connect()`ed (and immediately dropped) the keyboard every cycle.
///     That churn is what makes the gauge answer 0 right after a fresh connection.
///   * The link is kept once established, and `0x2A19` is subscribed with
///     `setNotifyValue(true)` so the keyboard pushes changes (CCCD write is plain
///     GATT, not a vendor HID command). A read is then only a fallback.
///   * Anything outside 1...100 is treated as "no reading" — a BLE keyboard
///     reporting 0 while still typing is a gauge artefact, not an empty battery.
final class NuPhyBatteryService: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let queue = DispatchQueue(label: "dev.a5580.devicebatterybar.bas")

    // All below are confined to `queue`.
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var batteryChar: CBCharacteristic?
    private var peripheralName: String?
    private var pending: CheckedContinuation<Int?, Never>?
    private var generation = 0
    private var retriesLeft = 0
    private var notifyRequested = false
    private var pushedPercent: Int?
    private var pushedAt: Date?

    /// A pushed (notification) value younger than this is trusted without
    /// issuing another GATT read.
    private static let pushedValueMaxAge: TimeInterval = 120

    func read() async -> DeviceState {
        // 1. Bluetooth BAS (preferred when connected — don't let a still-plugged
        //    dongle override a Bluetooth battery reading).
        if let pct = await readBASBattery() {
            return DeviceState(
                kind: .keyboard,
                name: peripheralName ?? "NuPhy Node75 LP",
                percent: pct,
                isCharging: false,
                isPresent: true,
                connectionLabel: "蓝牙",
                statusText: nil,
                warning: nil
            )
        }

        // 2. USB presence (read-only enumeration).
        switch Self.usbMode() {
        case .normal:
            return DeviceState(
                kind: .keyboard,
                name: "NuPhy Node75 LP",
                percent: nil,
                isCharging: false,
                isPresent: true,
                connectionLabel: "2.4G（仅在线）",
                statusText: "电量未知",
                warning: nil
            )
        case .wired:
            return DeviceState(
                kind: .keyboard,
                name: "NuPhy Node75 LP",
                percent: nil,
                isCharging: false,
                isPresent: true,
                connectionLabel: "有线",
                statusText: "电量未知",
                warning: nil
            )
        case .upgrader:
            return DeviceState(
                kind: .keyboard,
                name: "NuPhy Node75 LP",
                percent: nil,
                isCharging: false,
                isPresent: true,
                connectionLabel: "2.4G",
                statusText: nil,
                warning: "升级模式，请拔插接收器"
            )
        case nil:
            return .absent(kind: .keyboard, name: "NuPhy Node75 LP")
        }
    }

    // MARK: - CoreBluetooth BAS

    /// Valid battery percentages. 0 (and >100) are gauge artefacts: re-read once,
    /// then report "unknown" so the caller can keep the last good value.
    private static func isValid(_ raw: Int) -> Bool { (1...100).contains(raw) }

    private func readBASBattery(timeout: TimeInterval = 6) async -> Int? {
        // The keyboard just pushed a fresh value — no reason to poll it.
        if let pushed = pushedPercent, let at = pushedAt,
           Date().timeIntervalSince(at) < Self.pushedValueMaxAge {
            return pushed
        }
        return await withCheckedContinuation { (cont: CheckedContinuation<Int?, Never>) in
            queue.async { [weak self] in
                self?.begin(cont, timeout: timeout)
            }
        }
    }

    private func begin(_ cont: CheckedContinuation<Int?, Never>, timeout: TimeInterval) {
        // A manual refresh can race the timer; answer it from cache instead of
        // queueing a second GATT read.
        if pending != nil {
            cont.resume(returning: pushedPercent)
            return
        }
        pending = cont
        generation &+= 1
        let gen = generation
        retriesLeft = 1
        notifyRequested = false

        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, self.generation == gen else { return }
            self.finish(nil)
        }

        if central == nil {
            central = CBCentralManager(delegate: self, queue: queue)
            return // wait for centralManagerDidUpdateState
        }
        centralManagerDidUpdateState(central!)
    }

    private func finish(_ percent: Int?) {
        guard let cont = pending else { return }
        pending = nil
        generation &+= 1 // invalidate the timeout for this attempt
        cont.resume(returning: percent)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard pending != nil else { return }
        guard central.state == .poweredOn else {
            finish(nil)
            return
        }

        // Re-use the live link if we already have one: no re-discovery, no
        // reconnect, just one ATT read on the existing connection.
        if let p = peripheral, p.state == .connected {
            if let ch = batteryChar {
                p.readValue(for: ch)
            } else {
                p.discoverServices([CBUUID(string: "180F")])
            }
            return
        }

        let battery = CBUUID(string: "180F")
        let hid = CBUUID(string: "1812")
        let found = central.retrieveConnectedPeripherals(withServices: [battery, hid])
        let target = found.first { ($0.name ?? "").localizedCaseInsensitiveContains("Node") }
            ?? found.first { ($0.name ?? "").localizedCaseInsensitiveContains("NuPhy") }

        guard let p = target else {
            finish(nil)
            return
        }
        peripheralName = p.name
        peripheral = p
        p.delegate = self
        if p.state == .connected {
            p.discoverServices([battery])
        } else {
            // Paid at most once per app run / per real disconnect: the manager and
            // the link both stay alive afterwards.
            central.connect(p, options: nil)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([CBUUID(string: "180F")])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        self.peripheral = nil
        self.batteryChar = nil
        finish(nil)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        self.peripheral = nil
        self.batteryChar = nil
        notifyRequested = false
        pushedPercent = nil
        pushedAt = nil
        finish(nil)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if error != nil { finish(nil); return }
        guard let bat = peripheral.services?.first(where: { $0.uuid == CBUUID(string: "180F") }) else {
            if peripheral.services == nil || peripheral.services?.isEmpty == true {
                peripheral.discoverServices(nil)
                return
            }
            finish(nil)
            return
        }
        peripheral.discoverCharacteristics([CBUUID(string: "2A19")], for: bat)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if error != nil { finish(nil); return }
        guard let ch = service.characteristics?.first(where: { $0.uuid == CBUUID(string: "2A19") }) else {
            finish(nil)
            return
        }
        batteryChar = ch
        // Ask the keyboard to push changes (keyboards that don't support the CCCD
        // just answer with an error, which we ignore).
        if !notifyRequested && ch.properties.contains(.notify) {
            notifyRequested = true
            peripheral.setNotifyValue(true, for: ch)
        }
        peripheral.readValue(for: ch)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let raw = characteristic.value?.first.map(Int.init)

        // No poll in flight: this came from a notification. Cache it.
        if pending == nil {
            if let raw, Self.isValid(raw) {
                pushedPercent = raw
                pushedAt = Date()
            }
            return
        }

        if error != nil {
            finish(nil)
            return
        }
        guard let raw else {
            finish(nil)
            return
        }
        guard Self.isValid(raw) else {
            // Gauge not ready (typically right after a fresh connection): retry
            // once before giving up.
            if retriesLeft > 0 {
                retriesLeft -= 1
                let ch = characteristic
                queue.asyncAfter(deadline: .now() + 0.5) {
                    peripheral.readValue(for: ch)
                }
                return
            }
            finish(nil)
            return
        }
        pushedPercent = raw
        pushedAt = Date()
        finish(raw)
    }

    // MARK: - USB enumeration (read-only)

    enum NuPhyUSBMode {
        case normal     // 0x2620  2.4G dongle
        case wired      // 0x1030  wired
        case upgrader   // 0x1020  upgrader mode (danger)
    }

    static func usbMode() -> NuPhyUSBMode? {
        var pids = Set<Int>()
        var iterator: io_iterator_t = 0
        let matching = IOServiceMatching("IOUSBHostDevice")
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard kr == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }

        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer { IOObjectRelease(service) }
            if let vidNum = IORegistryEntryCreateCFProperty(service, "idVendor" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber,
               let pidNum = IORegistryEntryCreateCFProperty(service, "idProduct" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber,
               vidNum.intValue == 0x19F5 {
                pids.insert(pidNum.intValue)
            }
            service = IOIteratorNext(iterator)
        }

        if pids.contains(0x2620) { return .normal }
        if pids.contains(0x1030) { return .wired }
        if pids.contains(0x1020) { return .upgrader }
        return nil
    }
}

// All mutable state is confined to the serial `queue`, so the class is safe to
// cross concurrency domains.
extension NuPhyBatteryService: @unchecked Sendable {}
