import Foundation
import BatteryHistory

/// A single Logitech device parsed from OpenLogi output.
public struct LogitechDevice: Equatable, Sendable {
    public var name: String
    public var wpid: String
    public var serial: String
    public var kind: String?
    public var percent: Int
    public var status: String?
    public var isCharging: Bool
    public var online: Bool

    public init(
        name: String,
        wpid: String,
        serial: String = "",
        kind: String?,
        percent: Int,
        status: String?,
        isCharging: Bool,
        online: Bool = true
    ) {
        self.name = name
        self.wpid = wpid
        self.serial = serial
        self.kind = kind
        self.percent = percent
        self.status = status
        self.isCharging = isCharging
        self.online = online
    }

    public var identity: String {
        if !serial.isEmpty { return "serial:\(serial.lowercased())" }
        if !wpid.isEmpty { return "wpid:\(wpid.lowercased())" }
        return "name:\(name.lowercased())"
    }
}

public enum LogitechReadOutcome: Equatable, Sendable {
    case device(LogitechDevice)
    case noDevices
    case failed(String)
    case invalid(String)
}

public enum LogitechDeviceKindClass: Equatable {
    case mouse
    case nonMouse
    case missing
}

public enum LogitechParsing {
    public static func classify(kind: String?) -> LogitechDeviceKindClass {
        guard let raw = kind?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return .missing
        }
        let lower = raw.lowercased()
        if lower == "mouse" { return .mouse }
        return .nonMouse
    }

    /// OpenLogi reports "charging" vs "discharging" in the status text. A naive
    /// `contains("charging")` would also match "discharging", so exclude it first.
    public static func isCharging(from status: String?) -> Bool {
        guard let lower = status?.lowercased() else { return false }
        if lower.contains("discharging") { return false }
        return lower.contains("charging")
    }

    public static func isValidPercent(_ percent: Int) -> Bool {
        (0...100).contains(percent)
    }

    /// Shared selection for JSON and text paths. Known non-mice are never chosen.
    /// A missing type is accepted only when it matches a previously confirmed mouse.
    public static func selectMouse(
        from devices: [LogitechDevice],
        confirmedIdentity: String?
    ) -> LogitechDevice? {
        let online = devices.filter(\.online)
        var seen = Set<String>()
        var unique: [LogitechDevice] = []
        for device in online {
            let key = device.identity
            if seen.contains(key) { continue }
            seen.insert(key)
            unique.append(device)
        }

        if let mouse = unique.first(where: { classify(kind: $0.kind) == .mouse }) {
            return mouse
        }
        if let confirmedIdentity,
           let bound = unique.first(where: {
               classify(kind: $0.kind) == .missing && $0.identity == confirmedIdentity
           }) {
            return bound
        }
        return nil
    }

    public static func parseJSON(_ text: String) -> (devices: [LogitechDevice], inventory: String?)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8), !trimmed.isEmpty else { return nil }
        let decoder = JSONDecoder()

        if let envelope = try? decoder.decode(APIEnvelope.self, from: data) {
            if envelope.ok == false { return nil }
            guard let payload = envelope.data, let devices = payload.devices else { return nil }
            return (devices.compactMap(toDevice), payload.inventory)
        }
        if let list = try? decoder.decode([APIDevice].self, from: data) {
            return (list.compactMap(toDevice), nil)
        }
        return nil
    }

    public static func jsonFailureReason(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let envelope = try? JSONDecoder().decode(APIEnvelope.self, from: data),
              envelope.ok == false else { return nil }
        return "OpenLogi Agent 未就绪"
    }

    /// Sample line:
    ///   `slot 1 ○ MX Anywhere 3 (mouse, wpid=b037, battery=40% good (charging))`
    public static func parseList(_ output: String) -> [LogitechDevice] {
        var devices: [LogitechDevice] = []
        var seen = Set<String>()

        for raw in output.split(separator: "\n") {
            let s = String(raw).trimmingCharacters(in: .whitespaces)
            guard let bm = s.firstMatch(of: #/battery=(\d+)%/#),
                  let percent = Int(bm.output.1),
                  isValidPercent(percent) else { continue }

            var wpid = ""
            if let wm = s.firstMatch(of: #/wpid=([0-9a-fA-F]+)/#) {
                wpid = String(wm.output.1).lowercased()
            }

            var kind: String?
            if let km = s.firstMatch(of: #/\(([a-zA-Z]+),/#) {
                kind = String(km.output.1).lowercased()
            }

            var name: String
            if let nm = s.firstMatch(of: #/slot\s+\d+\s+\S+\s+(.+?)\s*\(/#) {
                name = String(nm.output.1).trimmingCharacters(in: .whitespaces)
            } else {
                name = s.components(separatedBy: " (").first ?? "Logitech"
                name = name.trimmingCharacters(in: .whitespaces)
            }

            var status: String?
            if let afterIdx = s.range(of: "battery=") {
                let tail = String(s[afterIdx.upperBound...])
                if let pctIdx = tail.range(of: "%") {
                    var st = String(tail[pctIdx.upperBound...])
                        .trimmingCharacters(in: .whitespaces)
                    while st.hasSuffix(")") { st.removeLast() }
                    st = st.trimmingCharacters(in: .whitespaces)
                    let opens = st.filter { $0 == "(" }.count
                    let closes = st.filter { $0 == ")" }.count
                    if opens > closes {
                        st += String(repeating: ")", count: opens - closes)
                    }
                    if !st.isEmpty { status = st }
                }
            }

            let device = LogitechDevice(
                name: name,
                wpid: wpid,
                kind: kind,
                percent: percent,
                status: status,
                isCharging: isCharging(from: status)
            )
            if seen.contains(device.identity) { continue }
            seen.insert(device.identity)
            devices.append(device)
        }
        return devices
    }

    public static func isPlausibleMousePercent(
        _ percent: Int,
        previous: BatteryHistorySample?,
        now: Date
    ) -> Bool {
        guard isValidPercent(percent) else { return false }
        if percent != 0 { return true }
        return BatterySampleFilter.isPlausibleZero(kind: BatterySampleFilter.mouseKind, previous: previous, now: now)
    }

    // MARK: - JSON shapes

    private struct APIBattery: Decodable {
        let percentage: Int?
        let level: String?
        let status: String?
    }

    private struct APIDevice: Decodable {
        let name: String?
        let product: String?
        let kind: String?
        let online: Bool?
        let battery: APIBattery?
        let wpid: String?
        let serial: String?
        let serialNumber: String?
    }

    private struct APIData: Decodable {
        let inventory: String?
        let devices: [APIDevice]?
    }

    private struct APIEnvelope: Decodable {
        let ok: Bool?
        let data: APIData?
    }

    private static func toDevice(_ api: APIDevice) -> LogitechDevice? {
        guard let battery = api.battery,
              let percent = battery.percentage,
              isValidPercent(percent) else { return nil }
        let status = combinedStatus(level: battery.level, status: battery.status)
        return LogitechDevice(
            name: api.name ?? api.product ?? "Logitech",
            wpid: (api.wpid ?? "").lowercased(),
            serial: api.serial ?? api.serialNumber ?? "",
            kind: api.kind,
            percent: percent,
            status: status,
            isCharging: isCharging(from: status),
            online: api.online != false
        )
    }

    private static func combinedStatus(level: String?, status: String?) -> String? {
        let l = level?.trimmingCharacters(in: .whitespaces)
        let s = status?.trimmingCharacters(in: .whitespaces)
        switch (l?.isEmpty == false ? l : nil, s?.isEmpty == false ? s : nil) {
        case let (l?, s?): return "\(l) (\(s))"
        case let (l?, nil): return l
        case let (nil, s?): return s
        default: return nil
        }
    }
}
