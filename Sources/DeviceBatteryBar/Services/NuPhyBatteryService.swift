import Foundation
import CoreBluetooth
import DeviceBatteryCore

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
    private var peripheralIdentity: String?
    private var waiters: [CheckedContinuation<KeyboardBASSnapshot, Never>] = []
    private var generation = 0
    private var activeGeneration = 0
    private var retriesLeft = 0
    private var notifyRequested = false
    private var pushedPercent: Int?
    private var pushedAt: Date?
    private var pushedSampleID: String?
    private var connected = false

    func read() async -> KeyboardReadResult {
        let bluetooth = await readBASSnapshot()
        // USB is enumerated even when Bluetooth succeeded so a later disconnect
        // can fall back without a second policy path. Display still prefers BAS.
        let usb = USBEnumeration.liveMode()
        return KeyboardReadResult(bluetooth: bluetooth, usbMode: usb)
    }

    static func usbMode() -> NuPhyUSBMode? {
        USBEnumeration.liveMode()
    }

    // MARK: - CoreBluetooth BAS

    private func readBASSnapshot(timeout: TimeInterval = 6) async -> KeyboardBASSnapshot {
        await withCheckedContinuation { (cont: CheckedContinuation<KeyboardBASSnapshot, Never>) in
            queue.async { [weak self] in
                self?.begin(cont, timeout: timeout)
            }
        }
    }

    private func currentSnapshot(isCache: Bool, readFailed: Bool) -> KeyboardBASSnapshot {
        KeyboardBASSnapshot(
            identity: peripheralIdentity,
            name: peripheralName,
            percent: pushedPercent,
            sampledAt: pushedAt,
            sampleID: pushedSampleID,
            isCache: isCache,
            isConnected: connected && peripheral?.state == .connected,
            readFailed: readFailed
        )
    }

    private func begin(_ cont: CheckedContinuation<KeyboardBASSnapshot, Never>, timeout: TimeInterval) {
        if !waiters.isEmpty {
            waiters.append(cont)
            return
        }

        if pushedPercent != nil, let at = pushedAt,
           Date().timeIntervalSince(at) < KeyboardReadingPolicy.cacheMaxAge,
           connected, peripheral?.state == .connected {
            cont.resume(returning: currentSnapshot(isCache: true, readFailed: false))
            return
        }

        waiters.append(cont)
        generation &+= 1
        activeGeneration = generation
        retriesLeft = 1
        notifyRequested = false
        let gen = activeGeneration

        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, self.activeGeneration == gen else { return }
            self.finish(self.currentSnapshot(isCache: false, readFailed: true))
        }

        if central == nil {
            central = CBCentralManager(delegate: self, queue: queue)
            return
        }
        centralManagerDidUpdateState(central!)
    }

    private func finish(_ snapshot: KeyboardBASSnapshot) {
        guard !waiters.isEmpty else { return }
        let pending = waiters
        waiters.removeAll()
        activeGeneration &+= 1
        for waiter in pending {
            waiter.resume(returning: snapshot)
        }
    }

    private func belongsToActivePeripheral(_ candidate: CBPeripheral) -> Bool {
        guard let peripheral else { return false }
        return candidate.identifier == peripheral.identifier
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard !waiters.isEmpty else { return }
        guard central.state == .poweredOn else {
            connected = false
            finish(KeyboardBASSnapshot(isConnected: false, readFailed: true))
            return
        }

        if let p = peripheral, p.state == .connected {
            connected = true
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
            connected = false
            finish(KeyboardBASSnapshot(isConnected: false, readFailed: true))
            return
        }

        if let previous = peripheral, previous.identifier != p.identifier {
            pushedPercent = nil
            pushedAt = nil
            pushedSampleID = nil
            batteryChar = nil
        }

        peripheralName = p.name
        peripheralIdentity = p.identifier.uuidString
        peripheral = p
        p.delegate = self
        if p.state == .connected {
            connected = true
            p.discoverServices([battery])
        } else {
            connected = false
            central.connect(p, options: nil)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard belongsToActivePeripheral(peripheral) else { return }
        connected = true
        peripheral.discoverServices([CBUUID(string: "180F")])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard belongsToActivePeripheral(peripheral) else { return }
        self.peripheral = nil
        self.batteryChar = nil
        connected = false
        pushedPercent = nil
        pushedAt = nil
        pushedSampleID = nil
        finish(KeyboardBASSnapshot(isConnected: false, readFailed: true))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard belongsToActivePeripheral(peripheral) else { return }
        self.peripheral = nil
        self.batteryChar = nil
        notifyRequested = false
        pushedPercent = nil
        pushedAt = nil
        pushedSampleID = nil
        connected = false
        finish(KeyboardBASSnapshot(
            identity: peripheral.identifier.uuidString,
            name: peripheral.name,
            isConnected: false,
            readFailed: true
        ))
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard belongsToActivePeripheral(peripheral) else { return }
        if error != nil { finish(currentSnapshot(isCache: false, readFailed: true)); return }
        guard let bat = peripheral.services?.first(where: { $0.uuid == CBUUID(string: "180F") }) else {
            if peripheral.services == nil || peripheral.services?.isEmpty == true {
                peripheral.discoverServices(nil)
                return
            }
            finish(currentSnapshot(isCache: false, readFailed: true))
            return
        }
        peripheral.discoverCharacteristics([CBUUID(string: "2A19")], for: bat)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard belongsToActivePeripheral(peripheral) else { return }
        if error != nil { finish(currentSnapshot(isCache: false, readFailed: true)); return }
        guard let ch = service.characteristics?.first(where: { $0.uuid == CBUUID(string: "2A19") }) else {
            finish(currentSnapshot(isCache: false, readFailed: true))
            return
        }
        batteryChar = ch
        if !notifyRequested && ch.properties.contains(.notify) {
            notifyRequested = true
            peripheral.setNotifyValue(true, for: ch)
        }
        peripheral.readValue(for: ch)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard belongsToActivePeripheral(peripheral) else { return }
        let raw = characteristic.value?.first.map(Int.init)
        let gen = activeGeneration

        if waiters.isEmpty {
            if let raw, KeyboardReadingPolicy.isValidPercent(raw) {
                recordPush(raw)
            }
            return
        }

        if error != nil {
            finish(currentSnapshot(isCache: false, readFailed: true))
            return
        }
        guard let raw else {
            finish(currentSnapshot(isCache: false, readFailed: true))
            return
        }
        guard KeyboardReadingPolicy.isValidPercent(raw) else {
            if retriesLeft > 0 {
                retriesLeft -= 1
                let ch = characteristic
                queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self, self.activeGeneration == gen, self.belongsToActivePeripheral(peripheral) else { return }
                    peripheral.readValue(for: ch)
                }
                return
            }
            finish(currentSnapshot(isCache: false, readFailed: true))
            return
        }
        recordPush(raw)
        finish(currentSnapshot(isCache: false, readFailed: false))
    }

    private func recordPush(_ raw: Int) {
        let at = Date()
        pushedPercent = raw
        pushedAt = at
        pushedSampleID = KeyboardReadingPolicy.makeSampleID(
            identity: peripheralIdentity,
            percent: raw,
            sampledAt: at
        )
        connected = true
    }
}

extension NuPhyBatteryService: @unchecked Sendable {}
