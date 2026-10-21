import Foundation

/// Which hardware role a device represents.
enum DeviceKind: String {
    case mouse
    case keyboard
}

/// Ring color classification for a device's menu-bar circle.
enum RingColor {
    case blue     // normal (>= 50%)
    case green    // charging / full
    case yellow   // low (< 50%)
    case red      // critical (<= 20%)
    case gray     // unknown / absent
}

/// A single device's battery + connection state.
struct DeviceState: Equatable {
    let kind: DeviceKind
    var name: String
    var percent: Int?            // nil == unknown
    var isCharging: Bool
    var isPresent: Bool
    var connectionLabel: String  // e.g. "蓝牙" / "2.4G（仅在线）" / "OpenLogi / Logi Bolt"
    var statusText: String?      // extra status, e.g. "good (charging)"
    var warning: String?         // e.g. upgrader-mode warning

    /// Whether the ring should render as an empty ring + question mark.
    var isUnknown: Bool {
        !isPresent || percent == nil
    }

    var ringColor: RingColor {
        guard isPresent else { return .gray }
        guard let percent else { return .gray }
        // Precedence: critical (red) > charging/full (green) > low (yellow) > normal (blue).
        if percent <= 20 { return .red }
        if isCharging || percent == 100 { return .green }
        if percent < 50 { return .yellow }
        return .blue
    }

    static func absent(kind: DeviceKind, name: String) -> DeviceState {
        DeviceState(
            kind: kind,
            name: name,
            percent: nil,
            isCharging: false,
            isPresent: false,
            connectionLabel: "无设备",
            statusText: nil,
            warning: nil
        )
    }
}

/// Combined snapshot of both devices.
struct BatterySnapshot: Equatable {
    var mouse: DeviceState
    var keyboard: DeviceState

    var allAbsent: Bool {
        !mouse.isPresent && !keyboard.isPresent
    }
}
