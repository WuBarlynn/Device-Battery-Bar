import Foundation

/// A candidate reading from one poll, before it is written to the history store.
public struct BatterySampleProposal: Equatable, Sendable {
    public var deviceKind: String
    public var deviceName: String
    public var percent: Int?
    public var isCharging: Bool
    public var isPresent: Bool
    /// `false` when the value is a carried-forward last-good reading, not a fresh query.
    public var isFreshReading: Bool
    /// Original sample time. When nil, the store uses the write time.
    public var sampledAt: Date?
    /// Stable identifier for one physical sample. Reused caches keep the same id.
    public var sampleID: String?

    public init(
        deviceKind: String,
        deviceName: String,
        percent: Int?,
        isCharging: Bool,
        isPresent: Bool,
        isFreshReading: Bool,
        sampledAt: Date? = nil,
        sampleID: String? = nil
    ) {
        self.deviceKind = deviceKind
        self.deviceName = deviceName
        self.percent = percent
        self.isCharging = isCharging
        self.isPresent = isPresent
        self.isFreshReading = isFreshReading
        self.sampledAt = sampledAt
        self.sampleID = sampleID
    }
}

/// One persisted history point.
public struct BatteryHistorySample: Equatable, Identifiable, Sendable {
    public var id: Int64
    public var deviceKind: String
    public var deviceName: String
    public var percent: Int
    public var isCharging: Bool
    public var recordedAt: Date

    public init(
        id: Int64,
        deviceKind: String,
        deviceName: String,
        percent: Int,
        isCharging: Bool,
        recordedAt: Date
    ) {
        self.id = id
        self.deviceKind = deviceKind
        self.deviceName = deviceName
        self.percent = percent
        self.isCharging = isCharging
        self.recordedAt = recordedAt
    }
}

/// Decides whether a poll result should be written to the history database.
///
/// Aligns with the existing 0% handling (commit 429b353 / `NuPhyBatteryService.isValid`):
/// a keyboard reading of 0 is a BLE gauge artefact and is never recorded. A mouse
/// 0 is only recorded when it is consistent with a realistic discharge from the
/// previous sample, not a sudden drop from a still-healthy level.
public enum BatterySampleFilter {
    public static let keyboardKind = "keyboard"
    public static let mouseKind = "mouse"

    public static func shouldRecord(
        _ proposal: BatterySampleProposal,
        previous: BatteryHistorySample?,
        now: Date = Date()
    ) -> Bool {
        guard proposal.isPresent, proposal.isFreshReading else { return false }
        guard let percent = proposal.percent, (0...100).contains(percent) else { return false }
        if percent == 0 {
            return isPlausibleZero(kind: proposal.deviceKind, previous: previous, now: now)
        }
        return true
    }

    /// Generous cap used only when the new reading is 0%: 20% per hour plus a
    /// 5-point slack (minimum slack 5). That rejects "80% then 0% on the next
    /// poll", but accepts "3% then 0%" as a real empty battery. A first 0%
    /// with no prior sample has no context and is skipped.
    public static func isPlausibleZero(
        kind: String,
        previous: BatteryHistorySample?,
        now: Date
    ) -> Bool {
        if kind == keyboardKind { return false }
        guard let previous else { return false }
        if previous.percent == 0 { return true }
        let elapsedHours = max(0, now.timeIntervalSince(previous.recordedAt) / 3600)
        let maxDrop = max(5, Int(ceil(elapsedHours * 20)) + 5)
        return previous.percent <= maxDrop
    }
}
