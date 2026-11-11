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

/// Two-stage low-battery gate for one device.
///
/// Why two stages: a single "≤20%" crossing lets one flaky reading fire an alert,
/// and a keyboard hovering at 18–20% re-fires every debounce window. Here the
/// level has to drop below `armThreshold` first (arm), then reach `fireThreshold`
/// or lower (fire); after firing nothing more happens until the level recovers to
/// `armThreshold` or above — normally while charging.
struct LowBatteryGate {
    let armThreshold: Int
    let fireThreshold: Int

    private(set) var armed = false
    private(set) var notified = false

    /// Feed one reading. Returns true at most once per arm→fire cycle.
    mutating func update(percent: Int, previousPercent: Int?) -> Bool {
        if percent >= armThreshold {
            armed = false
            notified = false
        } else if percent < armThreshold {
            armed = true
        }

        guard !notified, percent <= fireThreshold else { return false }

        // Either we watched it sit below the arm threshold, or it fell straight
        // through the fire line between two polls (30% → 18% never shows the
        // 20–30 window). A cold start with no previous reading counts as well:
        // the device really is that low, and the debounce keeps it to one alert.
        let crossedFireLine = previousPercent == nil || previousPercent! > fireThreshold
        guard armed || crossedFireLine else { return false }

        notified = true
        armed = false
        return true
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
