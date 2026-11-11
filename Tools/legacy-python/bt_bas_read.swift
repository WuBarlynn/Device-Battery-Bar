import Foundation
import CoreBluetooth

final class Reader: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private var central: CBCentralManager!
    private var target: CBPeripheral?
    private(set) var done = false
    private(set) var name: String?
    private(set) var percent: Int?
    private(set) var error: String?

    func start() {
        central = CBCentralManager(delegate: self, queue: nil)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else {
            error = "bt_not_powered_on:\(central.state.rawValue)"
            done = true
            return
        }
        let battery = CBUUID(string: "180F")
        let hid = CBUUID(string: "1812")
        let found = central.retrieveConnectedPeripherals(withServices: [battery, hid])
        target = found.first { ($0.name ?? "").localizedCaseInsensitiveContains("Node") }
            ?? found.first { ($0.name ?? "").localizedCaseInsensitiveContains("NuPhy") }
        guard let p = target else {
            error = "no_connected_nuphy_peripheral"
            done = true
            return
        }
        name = p.name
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
        self.error = "connect_fail:\(error?.localizedDescription ?? "?")"
        done = true
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error = error {
            self.error = "services:\(error.localizedDescription)"
            done = true
            return
        }
        guard let bat = peripheral.services?.first(where: { $0.uuid == CBUUID(string: "180F") }) else {
            // discover all once
            if peripheral.services == nil || peripheral.services?.isEmpty == true {
                peripheral.discoverServices(nil)
                return
            }
            self.error = "no_battery_service"
            done = true
            return
        }
        peripheral.discoverCharacteristics([CBUUID(string: "2A19")], for: bat)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error = error {
            self.error = "chars:\(error.localizedDescription)"
            done = true
            return
        }
        guard let ch = service.characteristics?.first(where: { $0.uuid == CBUUID(string: "2A19") }) else {
            self.error = "no_2A19"
            done = true
            return
        }
        peripheral.readValue(for: ch)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error = error {
            self.error = "read:\(error.localizedDescription)"
            done = true
            return
        }
        if let b = characteristic.value?.first {
            percent = Int(b)
        } else {
            self.error = "empty_value"
        }
        done = true
    }
}

let r = Reader()
r.start()
let deadline = Date().addingTimeInterval(6)
while !r.done && Date() < deadline {
    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
}
var out: [String: Any] = ["source": "corebluetooth_bas"]
if let n = r.name { out["name"] = n }
if let p = r.percent { out["percent"] = p; out["ok"] = true }
else { out["ok"] = false; out["error"] = r.error ?? (r.done ? "unknown" : "timeout") }
let data = try! JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])
FileHandle.standardOutput.write(data)
FileHandle.standardOutput.write("\n".data(using: .utf8)!)
