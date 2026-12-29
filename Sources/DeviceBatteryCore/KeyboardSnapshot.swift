import Foundation

/// One Bluetooth battery observation. Name, identity, percent, and time always
/// travel together so callers never mix fields from different updates.
public struct KeyboardBASSnapshot: Equatable, Sendable {
    public var identity: String?
    public var name: String?
    public var percent: Int?
    public var sampledAt: Date?
    public var sampleID: String?
    public var isCache: Bool
    public var isConnected: Bool
    public var readFailed: Bool

    public init(
        identity: String? = nil,
        name: String? = nil,
        percent: Int? = nil,
        sampledAt: Date? = nil,
        sampleID: String? = nil,
        isCache: Bool = false,
        isConnected: Bool = false,
        readFailed: Bool = false
    ) {
        self.identity = identity
        self.name = name
        self.percent = percent
        self.sampledAt = sampledAt
        self.sampleID = sampleID
        self.isCache = isCache
        self.isConnected = isConnected
        self.readFailed = readFailed
    }

    public static let disconnected = KeyboardBASSnapshot()
}

public struct KeyboardReadResult: Equatable, Sendable {
    public var bluetooth: KeyboardBASSnapshot
    public var usbMode: NuPhyUSBMode?

    public init(bluetooth: KeyboardBASSnapshot, usbMode: NuPhyUSBMode?) {
        self.bluetooth = bluetooth
        self.usbMode = usbMode
    }
}

/// In-memory last-good Bluetooth percentage used only while the link is still up.
public struct LastGoodKeyboardReading: Equatable, Sendable {
    public var identity: String?
    public var name: String
    public var percent: Int
    public var sampledAt: Date

    public init(identity: String?, name: String, percent: Int, sampledAt: Date) {
        self.identity = identity
        self.name = name
        self.percent = percent
        self.sampledAt = sampledAt
    }
}

public enum KeyboardReadingPolicy {
    public static let cacheMaxAge: TimeInterval = 120
    public static let carryForwardWindow: TimeInterval = 30 * 60

    public static func isValidPercent(_ raw: Int) -> Bool {
        (1...100).contains(raw)
    }

    public static func makeSampleID(identity: String?, percent: Int, sampledAt: Date) -> String {
        let stamp = String(format: "%.3f", sampledAt.timeIntervalSince1970)
        return "\(identity ?? "keyboard")|\(percent)|\(stamp)"
    }

    /// Apply the display / history / notification contract for one keyboard poll.
    public static func resolve(
        result: KeyboardReadResult,
        lastGood: LastGoodKeyboardReading?,
        lastCommittedSampleID: String?,
        now: Date
    ) -> (state: DeviceState, lastGood: LastGoodKeyboardReading?, shouldRecord: Bool) {
        let ble = result.bluetooth

        if ble.isConnected, let percent = ble.percent, isValidPercent(percent), let sampledAt = ble.sampledAt {
            let sampleID = ble.sampleID ?? makeSampleID(identity: ble.identity, percent: percent, sampledAt: sampledAt)
            let reused = ble.isCache || sampleID == lastCommittedSampleID
            let name = ble.name ?? lastGood?.name ?? "NuPhy Node75 LP"
            let state = DeviceState(
                kind: .keyboard,
                name: name,
                percent: percent,
                isCharging: false,
                isPresent: true,
                connection: .bluetooth,
                connectionLabel: ConnectionCopy.label(for: .bluetooth),
                statusText: reused ? nil : nil,
                warning: nil,
                identity: ble.identity,
                sampledAt: sampledAt,
                sampleID: sampleID,
                freshness: reused ? .cached : .fresh,
                bluetoothConnected: true
            )
            let good = LastGoodKeyboardReading(
                identity: ble.identity,
                name: name,
                percent: percent,
                sampledAt: sampledAt
            )
            return (state, good, !reused)
        }

        if ble.isConnected {
            // Link is up but this read failed or returned a gauge artefact.
            if let lastGood, now.timeIntervalSince(lastGood.sampledAt) <= carryForwardWindow {
                let state = DeviceState(
                    kind: .keyboard,
                    name: lastGood.name,
                    percent: lastGood.percent,
                    isCharging: false,
                    isPresent: true,
                    connection: .bluetooth,
                    connectionLabel: ConnectionCopy.label(for: .bluetooth),
                    statusText: "上次读数（本次读取失败）",
                    warning: nil,
                    identity: lastGood.identity,
                    sampledAt: lastGood.sampledAt,
                    sampleID: makeSampleID(identity: lastGood.identity, percent: lastGood.percent, sampledAt: lastGood.sampledAt),
                    freshness: .carriedForward,
                    bluetoothConnected: true
                )
                return (state, lastGood, false)
            }
            let state = DeviceState(
                kind: .keyboard,
                name: ble.name ?? lastGood?.name ?? "NuPhy Node75 LP",
                percent: nil,
                isCharging: false,
                isPresent: true,
                connection: .bluetooth,
                connectionLabel: ConnectionCopy.label(for: .bluetooth),
                statusText: "电量未知",
                warning: nil,
                identity: ble.identity,
                sampledAt: nil,
                sampleID: nil,
                freshness: .none,
                bluetoothConnected: true
            )
            return (state, lastGood, false)
        }

        // Confirmed disconnect, device switch, or USB-only: drop the Bluetooth value.
        switch result.usbMode {
        case .normal:
            return (usbState(connection: .receiverOnline, status: "电量未知", warning: nil), nil, false)
        case .wired:
            return (usbState(connection: .wired, status: "电量未知", warning: nil), nil, false)
        case .upgrader:
            return (usbState(connection: .upgrader, status: nil, warning: "升级模式，请拔插接收器"), nil, false)
        case nil:
            return (.absent(kind: .keyboard, name: "NuPhy Node75 LP"), nil, false)
        }
    }

    private static func usbState(connection: DeviceConnection, status: String?, warning: String?) -> DeviceState {
        DeviceState(
            kind: .keyboard,
            name: "NuPhy Node75 LP",
            percent: nil,
            isCharging: false,
            isPresent: true,
            connection: connection,
            connectionLabel: ConnectionCopy.label(for: connection),
            statusText: status,
            warning: warning,
            freshness: .none,
            bluetoothConnected: false
        )
    }
}
