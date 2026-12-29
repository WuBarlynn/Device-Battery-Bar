import Foundation

public enum BatteryAlertKind: String, Sendable, Equatable {
    case low
    case full
}

public struct BatteryAlertEvent: Equatable, Sendable {
    public var kind: DeviceKind
    public var alert: BatteryAlertKind
    public var name: String
    public var percent: Int

    public init(kind: DeviceKind, alert: BatteryAlertKind, name: String, percent: Int) {
        self.kind = kind
        self.alert = alert
        self.name = name
        self.percent = percent
    }
}

public struct NotificationChannelFlags: Equatable, Sendable {
    public var localEnabled: Bool
    public var barkEnabled: Bool
    public var gotifyEnabled: Bool
    public var lowPushEnabled: Bool
    public var fullPushEnabled: Bool

    public init(
        localEnabled: Bool = true,
        barkEnabled: Bool = false,
        gotifyEnabled: Bool = false,
        lowPushEnabled: Bool = true,
        fullPushEnabled: Bool = true
    ) {
        self.localEnabled = localEnabled
        self.barkEnabled = barkEnabled
        self.gotifyEnabled = gotifyEnabled
        self.lowPushEnabled = lowPushEnabled
        self.fullPushEnabled = fullPushEnabled
    }
}

public struct NotificationDispatchPlan: Equatable, Sendable {
    public var event: BatteryAlertEvent
    public var sendLocal: Bool
    public var sendBark: Bool
    public var sendGotify: Bool
}

/// Per-device trusted reading used by the alert state machine.
public struct TrustedBatteryReading: Equatable, Sendable {
    public var identity: String?
    public var percent: Int
    public var isCharging: Bool
    public var sampledAt: Date
    public var sampleID: String?

    public init(identity: String?, percent: Int, isCharging: Bool, sampledAt: Date, sampleID: String?) {
        self.identity = identity
        self.percent = percent
        self.isCharging = isCharging
        self.sampledAt = sampledAt
        self.sampleID = sampleID
    }
}

/// Suggested product rules from the optimization plan:
/// keyboard arms in 21–29%, fires at ≤20% after observation or a confirming re-read;
/// mouse fires on a >20% → ≤20% crossing, with a confirming re-read after a cold start.
public struct NotificationEngine: Sendable {
    public var debounceInterval: TimeInterval
    public var continuityLimit: TimeInterval

    private var lastTrusted: [DeviceKind: TrustedBatteryReading] = [:]
    private var keyboardArmed: [DeviceKind: Bool] = [:]
    private var keyboardNotified: [DeviceKind: Bool] = [:]
    private var pendingLowConfirm: [DeviceKind: Bool] = [:]
    private var lastLowAt: [DeviceKind: Date] = [:]
    private var lastFullAt: [DeviceKind: Date] = [:]
    private var skippedFirstSnapshot = false

    public init(debounceInterval: TimeInterval = 15 * 60, continuityLimit: TimeInterval = 120) {
        self.debounceInterval = debounceInterval
        self.continuityLimit = continuityLimit
    }

    public var needsConfirmationRead: Bool {
        pendingLowConfirm.values.contains(true)
    }

    public mutating func evaluate(
        snapshot: BatterySnapshot,
        now: Date
    ) -> [BatteryAlertEvent] {
        if !skippedFirstSnapshot {
            skippedFirstSnapshot = true
            rememberTrusted(snapshot, now: now)
            seedKeyboardArm(snapshot.keyboard)
            seedPendingIfColdLow(snapshot)
            return []
        }

        var events: [BatteryAlertEvent] = []
        events.append(contentsOf: evaluateDevice(snapshot.mouse, now: now))
        events.append(contentsOf: evaluateDevice(snapshot.keyboard, now: now))
        return events
    }

    public func plan(
        events: [BatteryAlertEvent],
        flags: NotificationChannelFlags
    ) -> [NotificationDispatchPlan] {
        events.map { event in
            let pushAllowed = event.alert == .low ? flags.lowPushEnabled : flags.fullPushEnabled
            return NotificationDispatchPlan(
                event: event,
                sendLocal: flags.localEnabled,
                sendBark: flags.barkEnabled && pushAllowed,
                sendGotify: flags.gotifyEnabled && pushAllowed
            )
        }
    }

    private mutating func evaluateDevice(_ state: DeviceState, now: Date) -> [BatteryAlertEvent] {
        guard isIndependentValid(state) else {
            // Failures, caches, and disconnects neither confirm nor recover.
            return []
        }
        guard let percent = state.percent, let sampledAt = state.sampledAt else { return [] }

        let previous = lastTrusted[state.kind]
        if let previous, previous.sampleID != nil, previous.sampleID == state.sampleID {
            return []
        }

        var events: [BatteryAlertEvent] = []
        if shouldNotifyLow(kind: state.kind, state: state, previous: previous, now: now) {
            if debounce(&lastLowAt[state.kind], now: now) {
                events.append(BatteryAlertEvent(kind: state.kind, alert: .low, name: state.name, percent: percent))
            }
        }
        if shouldNotifyFull(kind: state.kind, state: state, previous: previous, now: now) {
            if debounce(&lastFullAt[state.kind], now: now) {
                events.append(BatteryAlertEvent(kind: state.kind, alert: .full, name: state.name, percent: percent))
            }
        }

        lastTrusted[state.kind] = TrustedBatteryReading(
            identity: state.identity,
            percent: percent,
            isCharging: state.isCharging,
            sampledAt: sampledAt,
            sampleID: state.sampleID
        )
        return events
    }

    private mutating func shouldNotifyLow(
        kind: DeviceKind,
        state: DeviceState,
        previous: TrustedBatteryReading?,
        now: Date
    ) -> Bool {
        guard let percent = state.percent else { return false }

        switch kind {
        case .mouse:
            if percent > 20 {
                pendingLowConfirm[.mouse] = false
                return false
            }
            if pendingLowConfirm[.mouse] == true {
                pendingLowConfirm[.mouse] = false
                return percent <= 20
            }
            if previous == nil {
                pendingLowConfirm[.mouse] = true
                return false
            }
            return previous!.percent > 20 && percent <= 20

        case .keyboard:
            if percent >= 30 {
                keyboardArmed[.keyboard] = false
                keyboardNotified[.keyboard] = false
                pendingLowConfirm[.keyboard] = false
                return false
            }
            if percent < 30 && percent > 20 {
                keyboardArmed[.keyboard] = true
                pendingLowConfirm[.keyboard] = false
                return false
            }
            // percent <= 20
            if keyboardNotified[.keyboard] == true { return false }
            if keyboardArmed[.keyboard] == true {
                keyboardNotified[.keyboard] = true
                keyboardArmed[.keyboard] = false
                pendingLowConfirm[.keyboard] = false
                return true
            }
            if pendingLowConfirm[.keyboard] == true {
                pendingLowConfirm[.keyboard] = false
                keyboardNotified[.keyboard] = true
                return true
            }
            // Direct drop from ≥30, or cold start already low: wait for confirmation.
            pendingLowConfirm[.keyboard] = true
            return false
        }
    }

    private func shouldNotifyFull(
        kind: DeviceKind,
        state: DeviceState,
        previous: TrustedBatteryReading?,
        now: Date
    ) -> Bool {
        guard state.percent == 100, let previous else { return false }
        if let identity = state.identity, let previousID = previous.identity, identity != previousID {
            return false
        }
        let gap = (state.sampledAt ?? now).timeIntervalSince(previous.sampledAt)
        guard gap <= continuityLimit else { return false }
        guard previous.percent < 100 else { return false }
        if kind == .mouse {
            return previous.isCharging
        }
        return true
    }

    private func isIndependentValid(_ state: DeviceState) -> Bool {
        state.isPresent
            && state.percent != nil
            && state.freshness == .fresh
            && state.connection != .readFailed
            && state.connection != .dataAnomaly
            && state.connection != .absent
    }

    private mutating func rememberTrusted(_ snapshot: BatterySnapshot, now: Date) {
        for state in [snapshot.mouse, snapshot.keyboard] where isIndependentValid(state) {
            if let percent = state.percent, let sampledAt = state.sampledAt {
                lastTrusted[state.kind] = TrustedBatteryReading(
                    identity: state.identity,
                    percent: percent,
                    isCharging: state.isCharging,
                    sampledAt: sampledAt,
                    sampleID: state.sampleID
                )
            }
        }
    }

    private mutating func seedKeyboardArm(_ state: DeviceState) {
        guard isIndependentValid(state), let percent = state.percent else { return }
        if percent < 30 && percent > 20 {
            keyboardArmed[.keyboard] = true
        }
    }

    private mutating func seedPendingIfColdLow(_ snapshot: BatterySnapshot) {
        if isIndependentValid(snapshot.mouse), let percent = snapshot.mouse.percent, percent <= 20 {
            pendingLowConfirm[.mouse] = true
        }
        if isIndependentValid(snapshot.keyboard), let percent = snapshot.keyboard.percent, percent <= 20 {
            pendingLowConfirm[.keyboard] = true
        }
    }

    private func debounce(_ last: inout Date?, now: Date) -> Bool {
        if let last, now.timeIntervalSince(last) < debounceInterval { return false }
        last = now
        return true
    }
}
