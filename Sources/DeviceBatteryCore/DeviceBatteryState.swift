import Foundation

/// Which hardware role a device represents.
public enum DeviceKind: String, Sendable, Equatable {
    case mouse
    case keyboard
}

/// Ring color classification for a device's menu-bar circle.
public enum RingColor: Sendable, Equatable {
    case blue     // normal (>= 50%)
    case green    // charging / full
    case yellow   // 21%–49% and not charging
    case red      // critical (<= 20%), including while charging
    case gray     // unknown / absent
}

/// How the device is currently reached. Chinese labels are produced only in the UI.
public enum DeviceConnection: String, Sendable, Equatable {
    case bluetooth
    case receiverOnline
    case wired
    case upgrader
    case openLogi
    case readFailed
    case dataAnomaly
    case absent
}

/// Whether a displayed percentage is a new sample, a reused cache, or a carry-forward.
public enum ReadingFreshness: String, Sendable, Equatable {
    case fresh
    case cached
    case carriedForward
    case none
}

/// A single device's battery + connection state.
public struct DeviceState: Equatable, Sendable {
    public let kind: DeviceKind
    public var name: String
    public var percent: Int?            // nil == unknown
    public var isCharging: Bool
    public var isPresent: Bool
    public var connection: DeviceConnection
    public var connectionLabel: String  // e.g. "蓝牙" / "2.4G（仅在线）" / "OpenLogi / Logi Bolt"
    public var statusText: String?      // extra status, e.g. "good (charging)"
    public var warning: String?         // e.g. upgrader-mode warning
    public var identity: String?
    public var sampledAt: Date?
    public var sampleID: String?
    public var freshness: ReadingFreshness
    public var bluetoothConnected: Bool

    public init(
        kind: DeviceKind,
        name: String,
        percent: Int?,
        isCharging: Bool,
        isPresent: Bool,
        connection: DeviceConnection,
        connectionLabel: String,
        statusText: String?,
        warning: String?,
        identity: String? = nil,
        sampledAt: Date? = nil,
        sampleID: String? = nil,
        freshness: ReadingFreshness = .none,
        bluetoothConnected: Bool = false
    ) {
        self.kind = kind
        self.name = name
        self.percent = percent
        self.isCharging = isCharging
        self.isPresent = isPresent
        self.connection = connection
        self.connectionLabel = connectionLabel
        self.statusText = statusText
        self.warning = warning
        self.identity = identity
        self.sampledAt = sampledAt
        self.sampleID = sampleID
        self.freshness = freshness
        self.bluetoothConnected = bluetoothConnected
    }

    /// Whether the ring should render as an empty ring + question mark.
    public var isUnknown: Bool {
        !isPresent || percent == nil
    }

    public var ringColor: RingColor {
        guard isPresent else { return .gray }
        guard let percent else { return .gray }
        // Precedence: critical (red) > charging/full (green) > low (yellow) > normal (blue).
        if percent <= 20 { return .red }
        if isCharging || percent == 100 { return .green }
        if percent < 50 { return .yellow }
        return .blue
    }

    public static func absent(kind: DeviceKind, name: String) -> DeviceState {
        DeviceState(
            kind: kind,
            name: name,
            percent: nil,
            isCharging: false,
            isPresent: false,
            connection: .absent,
            connectionLabel: "无设备",
            statusText: nil,
            warning: nil
        )
    }
}

/// Combined snapshot of both devices.
public struct BatterySnapshot: Equatable, Sendable {
    public var mouse: DeviceState
    public var keyboard: DeviceState

    public init(mouse: DeviceState, keyboard: DeviceState) {
        self.mouse = mouse
        self.keyboard = keyboard
    }

    public var allAbsent: Bool {
        !mouse.isPresent && !keyboard.isPresent
    }
}

public enum ConnectionCopy {
    public static func label(for connection: DeviceConnection) -> String {
        switch connection {
        case .bluetooth: return "蓝牙"
        case .receiverOnline: return "2.4G（仅在线）"
        case .wired: return "有线"
        case .upgrader: return "2.4G"
        case .openLogi: return "OpenLogi / Logi Bolt"
        case .readFailed: return "读取失败"
        case .dataAnomaly: return "数据异常"
        case .absent: return "无设备"
        }
    }
}
