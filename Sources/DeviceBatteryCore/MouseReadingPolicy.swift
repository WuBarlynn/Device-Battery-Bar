import Foundation
import BatteryHistory

public struct LastGoodMouseReading: Equatable, Sendable {
    public var identity: String
    public var name: String
    public var percent: Int
    public var sampledAt: Date
    public var isCharging: Bool

    public init(identity: String, name: String, percent: Int, sampledAt: Date, isCharging: Bool) {
        self.identity = identity
        self.name = name
        self.percent = percent
        self.sampledAt = sampledAt
        self.isCharging = isCharging
    }

    public var asHistorySample: BatteryHistorySample {
        BatteryHistorySample(
            id: 0,
            deviceKind: BatterySampleFilter.mouseKind,
            deviceName: name,
            percent: percent,
            isCharging: isCharging,
            recordedAt: sampledAt
        )
    }
}

public enum MouseReadingPolicy {
    public static func resolve(
        outcome: LogitechReadOutcome,
        previous: LastGoodMouseReading?,
        lastCommittedSampleID: String?,
        now: Date
    ) -> (state: DeviceState, lastGood: LastGoodMouseReading?, shouldRecord: Bool, confirmedIdentity: String?) {
        switch outcome {
        case .device(let device):
            let previousSample = previous?.asHistorySample
            guard LogitechParsing.isPlausibleMousePercent(device.percent, previous: previousSample, now: now) else {
                let state = DeviceState(
                    kind: .mouse,
                    name: device.name,
                    percent: nil,
                    isCharging: false,
                    isPresent: true,
                    connection: .dataAnomaly,
                    connectionLabel: ConnectionCopy.label(for: .dataAnomaly),
                    statusText: nil,
                    warning: "读数异常，已忽略",
                    identity: device.identity,
                    freshness: .none
                )
                return (state, previous, false, previous?.identity)
            }

            let sampleID = "\(device.identity)|\(device.percent)|\(String(format: "%.3f", now.timeIntervalSince1970))"
            let reused = sampleID == lastCommittedSampleID
            let state = DeviceState(
                kind: .mouse,
                name: device.name,
                percent: device.percent,
                isCharging: device.isCharging,
                isPresent: true,
                connection: .openLogi,
                connectionLabel: ConnectionCopy.label(for: .openLogi),
                statusText: device.status,
                warning: nil,
                identity: device.identity,
                sampledAt: now,
                sampleID: sampleID,
                freshness: reused ? .cached : .fresh
            )
            let good = LastGoodMouseReading(
                identity: device.identity,
                name: device.name,
                percent: device.percent,
                sampledAt: now,
                isCharging: device.isCharging
            )
            return (state, good, !reused, device.identity)

        case .noDevices:
            return (.absent(kind: .mouse, name: "罗技鼠标"), nil, false, nil)

        case .failed(let reason):
            let state = DeviceState(
                kind: .mouse,
                name: "罗技鼠标",
                percent: nil,
                isCharging: false,
                isPresent: true,
                connection: .readFailed,
                connectionLabel: ConnectionCopy.label(for: .readFailed),
                statusText: nil,
                warning: reason,
                freshness: .none
            )
            return (state, previous, false, previous?.identity)

        case .invalid(let reason):
            let state = DeviceState(
                kind: .mouse,
                name: "罗技鼠标",
                percent: nil,
                isCharging: false,
                isPresent: true,
                connection: .dataAnomaly,
                connectionLabel: ConnectionCopy.label(for: .dataAnomaly),
                statusText: nil,
                warning: reason,
                freshness: .none
            )
            return (state, previous, false, previous?.identity)
        }
    }
}
