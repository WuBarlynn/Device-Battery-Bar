import Foundation

public struct BatteryChargeEvent: Equatable, Identifiable, Sendable {
    public var id: String
    public var start: Date
    public var end: Date
    public var fromPercent: Int
    public var toPercent: Int
    /// Neither connected device necessarily reports a charging flag; a sustained
    /// rise in percentage is then treated as an inferred charge.
    public var isInferred: Bool
    public var crossesGap: Bool
    public var isOngoing: Bool

    public var gained: Int { max(0, toPercent - fromPercent) }
}

/// Display-only charging information for one bucket. Flagged and inferred
/// charging are represented identically; stored samples remain unchanged.
public struct BatteryBucketCharge: Equatable, Sendable {
    public var gained: Int
    public var fromPercent: Int
    public var toPercent: Int
    public var isOngoing: Bool

    public var label: String {
        if isOngoing {
            return gained > 0 ? "充电中 · +\(gained)%" : "充电中"
        }
        return gained > 0 ? "充电 +\(gained)%" : "充电中"
    }
}

/// A connection between adjacent displayed buckets, including its charging state.
public struct BatteryChartSegment: Identifiable, Equatable, Sendable {
    public var id: Date { to.start }
    public var from: BatteryHistoryBucket
    public var to: BatteryHistoryBucket
    public var series: Int
    public var isCharging: Bool
}

public struct BatteryHistoryReport: Sendable {
    public var charging: [Date: BatteryBucketCharge] = [:]
    public var buckets: [BatteryHistoryBucket] = []
    public var segments: [Date: Int] = [:]
    public var charges: [BatteryChargeEvent] = []
    public var sampleCount = 0
    public var first: BatteryHistorySample?
    public var last: BatteryHistorySample?
    public var minimum: Int?
    public var maximum: Int?
    public var consumed = 0
    public var consumedAcrossGaps = 0
    public var gained = 0
    public var duration: TimeInterval = 0

    public init() {}

    /// Build connected runs for display. A rise into a charging bucket is
    /// charging regardless of whether the device reported a charging flag.
    public var chartSegments: [BatteryChartSegment] {
        guard buckets.count > 1 else { return [] }
        var result: [BatteryChartSegment] = []
        var series = 0
        for i in 1..<buckets.count {
            let a = buckets[i - 1], b = buckets[i]
            guard segments[a.start] == segments[b.start] else { continue }
            let isCharging = charging[b.start] != nil
            if let prev = result.last,
               prev.to.start == a.start, prev.isCharging == isCharging {
                // Same run.
            } else {
                series += 1
            }
            result.append(BatteryChartSegment(from: a, to: b, series: series, isCharging: isCharging))
        }
        return result
    }

    public var averagePerDay: Double? {
        guard duration >= 10 * 60 else { return nil }
        return Double(consumed) / duration * 86400
    }

    public var averagePerHour: Double? {
        averagePerDay.map { $0 / 24 }
    }

    public var daysPerFullCharge: Double? {
        guard let rate = averagePerDay, rate > 0 else { return nil }
        return 100 / rate
    }

    public func remainingDays(for percent: Int) -> Double? {
        guard let rate = averagePerDay, rate > 0 else { return nil }
        return Double(percent) / rate
    }
}

public enum BatteryHistoryAnalysis {
    /// A gap longer than two hourly intervals is shown as unobserved time.
    public static let gapInterval: TimeInterval = 2 * 3600

    /// Consumption is the sum of decreases below the lowest level since the last
    /// charge. Small rebounds (keyboard ±1–2%) therefore do not inflate usage.
    /// Charging is recognized by the charging flag or a sustained rise of at
    /// least 3 percentage points. This only affects analysis, never stored data.
    public static func report(
        samples input: [BatteryHistorySample],
        baseline: BatteryHistorySample? = nil,
        period: BatteryHistoryPeriod,
        size: BatteryHistoryBucketSize,
        calendar: Calendar = .current,
        alreadySorted: Bool = false
    ) -> BatteryHistoryReport {
        let filtered = input.filter { period.contains($0.recordedAt) }
        let samples = (alreadySorted && isSorted(filtered)) ? filtered : sorted(filtered)
        var report = BatteryHistoryReport()
        guard !samples.isEmpty else { return report }

        var buckets = BatteryHistoryBucketing.buckets(from: samples, size: size, calendar: calendar)
        var index: [Date: Int] = [:]
        for (i, bucket) in buckets.enumerated() { index[bucket.start] = i }

        report.sampleCount = samples.count
        report.first = samples.first
        report.last = samples.last
        report.minimum = samples.map(\.percent).min()
        report.maximum = samples.map(\.percent).max()

        var sequence = samples
        if let baseline, baseline.recordedAt < period.start {
            sequence.insert(baseline, at: 0)
        }

        var low = sequence[0].percent
        var active: BatteryChargeEvent?
        var lastIncrease: Date?
        var pendingRise: BatteryHistorySample?
        var cache = BucketCache(size: size, calendar: calendar)

        if baseline == nil || sequence.count == samples.count {
            if sequence[0].isCharging && !samples.isEmpty {
                let s = sequence[0]
                active = BatteryChargeEvent(
                    id: String(s.id), start: s.recordedAt, end: s.recordedAt,
                    fromPercent: s.percent, toPercent: s.percent,
                    isInferred: false, crossesGap: false, isOngoing: false
                )
            }
        } else if let baseline, baseline.isCharging {
            // Carry a charging session across the left boundary only if the
            // selected period continues it.
            if samples[0].isCharging || samples[0].percent > baseline.percent {
                active = BatteryChargeEvent(
                    id: String(samples[0].id), start: baseline.recordedAt, end: baseline.recordedAt,
                    fromPercent: baseline.percent, toPercent: baseline.percent,
                    isInferred: false,
                    crossesGap: samples[0].recordedAt.timeIntervalSince(baseline.recordedAt) > gapInterval,
                    isOngoing: false
                )
            }
            low = baseline.percent
        }

        func markCharging(_ sample: BatteryHistorySample, from: Int, gain: Int) {
            let start = cache.start(sample.recordedAt)
            if var info = report.charging[start] {
                info.gained += max(0, gain)
                info.toPercent = max(info.toPercent, sample.percent)
                report.charging[start] = info
            } else {
                report.charging[start] = BatteryBucketCharge(
                    gained: max(0, gain),
                    fromPercent: from,
                    toPercent: sample.percent,
                    isOngoing: false
                )
            }
        }

        if let event = active, baseline == nil || baseline!.recordedAt >= period.start {
            markCharging(sequence[0], from: event.fromPercent, gain: 0)
        }

        func closeCharge() {
            guard let event = active else { return }
            report.charges.append(event)
            report.gained += event.gained
            low = event.toPercent
            active = nil
            lastIncrease = nil
            pendingRise = nil
        }

        if sequence.count > 1 {
            var skipBefore = 0
            var previousIndex = 0
            for i in 1..<sequence.count {
                if i < skipBefore { continue }
                let cur = sequence[i]
                let lastIndex = previousIndex
                let prev = sequence[previousIndex]
                previousIndex = i
                let gap = cur.recordedAt.timeIntervalSince(prev.recordedAt) > gapInterval

                if var event = active {
                    let rising = cur.percent > event.toPercent
                    let plateau = event.isInferred && cur.percent == event.toPercent
                        && cur.recordedAt.timeIntervalSince(lastIncrease ?? prev.recordedAt) <= 30 * 60
                    let minorDip = event.isInferred && cur.percent < event.toPercent
                        && event.toPercent - cur.percent <= 2
                        && cur.recordedAt.timeIntervalSince(lastIncrease ?? prev.recordedAt) <= 10 * 60
                        && continuesRising(sequence, after: i, peak: event.toPercent)

                    if cur.isCharging || rising || plateau || minorDip {
                        markCharging(cur, from: event.toPercent, gain: max(0, cur.percent - event.toPercent))
                        if rising || cur.isCharging || plateau {
                            event.end = cur.recordedAt
                        }
                        event.toPercent = max(event.toPercent, cur.percent)
                        if cur.isCharging { event.isInferred = false }
                        if rising { lastIncrease = cur.recordedAt }
                        event.crossesGap = event.crossesGap || (gap && rising)
                        active = event
                        if rising { low = event.toPercent }
                        continue
                    }
                    closeCharge()
                }

                let rise = cur.percent - low
                if !cur.isCharging && rise >= 3,
                   let resume = transientReturnIndex(sequence, from: i, low: low) {
                    skipBefore = resume
                    previousIndex = lastIndex
                    pendingRise = nil
                    continue
                }
                if cur.isCharging || rise >= 3 {
                    let begin = pendingRise ?? prev
                    let event = BatteryChargeEvent(
                        id: String(cur.id),
                        start: begin.recordedAt,
                        end: cur.recordedAt,
                        fromPercent: low,
                        toPercent: max(low, cur.percent),
                        isInferred: !cur.isCharging,
                        crossesGap: cur.recordedAt.timeIntervalSince(begin.recordedAt) > gapInterval,
                        isOngoing: false
                    )
                    markCharging(cur, from: event.fromPercent, gain: event.gained)
                    active = event
                    low = event.toPercent
                    lastIncrease = cur.recordedAt
                    pendingRise = nil
                    continue
                }

                if cur.percent < low {
                    let drop = low - cur.percent
                    report.consumed += drop
                    if gap { report.consumedAcrossGaps += drop }
                    let start = cache.start(cur.recordedAt)
                    if let b = index[start] { buckets[b].consumed += drop }
                    low = cur.percent
                    pendingRise = nil
                } else if cur.percent > low {
                    if pendingRise == nil { pendingRise = prev }
                } else {
                    pendingRise = nil
                }
            }
        }

        if var event = active {
            // An active charging event reaching the latest sample is ongoing,
            // whether reported by the device or inferred from rising levels.
            event.isOngoing = period.endInclusive
            active = event
            closeCharge()
        }

        let begin: Date
        if let baseline, baseline.recordedAt < period.start {
            begin = min(period.start, samples[0].recordedAt)
        } else {
            begin = samples[0].recordedAt
        }
        report.duration = max(0, samples[samples.count - 1].recordedAt.timeIntervalSince(begin))

        var segment = 0
        for i in buckets.indices {
            if i > 0 {
                let expected = BatteryHistoryBucketing.endOfBucket(buckets[i - 1].start, size: size, calendar: calendar)
                if abs(buckets[i].start.timeIntervalSince(expected)) > 1 { segment += 1 }
            }
            report.segments[buckets[i].start] = segment
        }
        if report.charges.last?.isOngoing == true, let last = samples.last {
            let start = cache.start(last.recordedAt)
            report.charging[start]?.isOngoing = true
        }
        report.buckets = buckets
        return report
    }

    public static func isSorted(_ samples: [BatteryHistorySample]) -> Bool {
        guard samples.count > 1 else { return true }
        for i in 1..<samples.count {
            let prev = samples[i - 1]
            let cur = samples[i]
            if cur.recordedAt < prev.recordedAt { return false }
            if cur.recordedAt == prev.recordedAt && cur.id < prev.id { return false }
        }
        return true
    }

    private static func sorted(_ samples: [BatteryHistorySample]) -> [BatteryHistorySample] {
        samples.sorted {
            $0.recordedAt == $1.recordedAt ? $0.id < $1.id : $0.recordedAt < $1.recordedAt
        }
    }

    private static func continuesRising(_ s: [BatteryHistorySample], after i: Int, peak: Int) -> Bool {
        var j = i + 1
        while j < s.count && s[j].recordedAt.timeIntervalSince(s[i].recordedAt) <= 30 * 60 {
            if s[j].percent > peak { return true }
            if s[j].percent < peak - 2 { return false }
            j += 1
        }
        return false
    }

    /// Returns the index where a small unflagged rebound (<= 5 points) falls
    /// back to the previous low within two hours, e.g. a temporary gauge jump.
    private static func transientReturnIndex(_ s: [BatteryHistorySample], from start: Int, low: Int) -> Int? {
        var j = start
        while j < s.count {
            if s[j].isCharging || s[j].recordedAt.timeIntervalSince(s[start].recordedAt) > 2 * 3600 { return nil }
            if s[j].percent <= low { return j }
            if s[j].percent - low > 5 { return nil }
            j += 1
        }
        return nil
    }
}
