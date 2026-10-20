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
final class NuPhyBatteryService: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private var central: CBCentralManager?
    private var target: CBPeripheral?
    private var peripheralName: String?
    private var continuation: CheckedContinuation<Int?, Never>?
    private var hasFinished = false
    private let queue = DispatchQueue(label: "dev.a5580.devicebatterybar.bas")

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

    private func readBASBattery(timeout: TimeInterval = 6) async -> Int? {
        await withCheckedContinuation { (cont: CheckedContinuation<Int?, Never>) in
            queue.async { [weak self] in
                self?.begin(continuation: cont, timeout: timeout)
            }
        }
    }

    private func begin(continuation cont: CheckedContinuation<Int?, Never>, timeout: TimeInterval) {
        self.continuation = cont
        self.hasFinished = false
        self.peripheralName = nil
        self.central = CBCentralManager(delegate: self, queue: queue)
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.finish(nil)
        }
    }

    private func finish(_ percent: Int?) {
        // All delegate callbacks and the timeout run on the serial `queue`,
        // so `hasFinished` is mutated safely.
        guard !hasFinished, let cont = continuation else { return }
        hasFinished = true
        continuation = nil
        cont.resume(returning: percent)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else {
            finish(nil)
            return
        }
        let battery = CBUUID(string: "180F")
        let hid = CBUUID(string: "1812")
        let found = central.retrieveConnectedPeripherals(withServices: [battery, hid])
        target = found.first { ($0.name ?? "").localizedCaseInsensitiveContains("Node") }
            ?? found.first { ($0.name ?? "").localizedCaseInsensitiveContains("NuPhy") }

        guard let p = target else {
            finish(nil)
            return
        }
        peripheralName = p.name
        p.delegate = self
        if p.state == .connected {
            p.discoverServices([battery])
        } else {
            central.connect(p, options: nil)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([CBUUID(string: "180F")])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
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
        peripheral.readValue(for: ch)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if error != nil { finish(nil); return }
        if let b = characteristic.value?.first {
            finish(Int(b))
        } else {
            finish(nil)
        }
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
