import Foundation

/// One display point on the history chart: a calendar-aligned time bucket
/// reduced to a single percentage.
public struct BatteryHistoryBucket: Equatable, Identifiable, Sendable {
    public var id: Date { start }
    /// Inclusive start of the hour / 6-hour / day window (local calendar).
    public var start: Date
    public var percent: Int
    public var isCharging: Bool
    /// Timestamp of the sample chosen for this bucket (the last reading).
    public var recordedAt: Date
    public var sampleCount: Int

    public init(
        start: Date,
        percent: Int,
        isCharging: Bool,
        recordedAt: Date,
        sampleCount: Int
    ) {
        self.start = start
        self.percent = percent
        self.isCharging = isCharging
        self.recordedAt = recordedAt
        self.sampleCount = sampleCount
    }
}

/// Chart interval for one of the three history ranges.
public enum BatteryHistoryBucketSize: Equatable, Sendable {
    /// 24-hour range: one point per calendar hour.
    case hour
    /// 7-day range: one point per quarter-day (00/06/12/18).
    case sixHours
    /// 30-day range: one point per calendar day.
    case day
}

/// Aggregates raw poll samples into the points drawn on the history chart.
///
/// Rule: each bucket keeps the **last** sample (latest `recordedAt`, then
/// higher `id` on a tie). Empty buckets are omitted so they appear as gaps
/// rather than invented 0% values. Lines may still connect across a gap.
public enum BatteryHistoryBucketing {
    /// Start of the calendar-aligned bucket that contains `date`.
    public static func startOfBucket(
        _ date: Date,
        size: BatteryHistoryBucketSize,
        calendar: Calendar = .current
    ) -> Date {
        switch size {
        case .hour:
            let comps = calendar.dateComponents([.year, .month, .day, .hour], from: date)
            return calendar.date(from: comps) ?? date
        case .sixHours:
            var comps = calendar.dateComponents([.year, .month, .day, .hour], from: date)
            let hour = comps.hour ?? 0
            comps.hour = hour - (hour % 6)
            comps.minute = 0
            comps.second = 0
            comps.nanosecond = 0
            return calendar.date(from: comps) ?? date
        case .day:
            return calendar.startOfDay(for: date)
        }
    }

    public static func date(byAddingBuckets value: Int, to start: Date, size: BatteryHistoryBucketSize, calendar: Calendar = .current) -> Date? {
        switch size {
        case .hour:
            return calendar.date(byAdding: .hour, value: value, to: start)
        case .sixHours:
            return calendar.date(byAdding: .hour, value: value * 6, to: start)
        case .day:
            return calendar.date(byAdding: .day, value: value, to: start)
        }
    }

    /// Tick marks covering every bucket from the bucket that contains `from`
    /// through the last bucket start that is ≤ `to`.
    public static func bucketStarts(
        from: Date,
        to: Date,
        size: BatteryHistoryBucketSize,
        calendar: Calendar = .current
    ) -> [Date] {
        var starts: [Date] = []
        var current = startOfBucket(from, size: size, calendar: calendar)
        // Safety cap: 24h + 7d*4 + 30d plus slack, never an infinite loop.
        for _ in 0..<400 {
            if current > to { break }
            starts.append(current)
            guard let next = date(byAddingBuckets: 1, to: current, size: size, calendar: calendar),
                  next > current else { break }
            current = next
        }
        return starts
    }

    public static func buckets(
        from samples: [BatteryHistorySample],
        size: BatteryHistoryBucketSize,
        calendar: Calendar = .current
    ) -> [BatteryHistoryBucket] {
        var last: [Date: BatteryHistorySample] = [:]
        var counts: [Date: Int] = [:]
        for sample in samples {
            let start = startOfBucket(sample.recordedAt, size: size, calendar: calendar)
            counts[start, default: 0] += 1
            if let existing = last[start] {
                if sample.recordedAt > existing.recordedAt
                    || (sample.recordedAt == existing.recordedAt && sample.id > existing.id) {
                    last[start] = sample
                }
            } else {
                last[start] = sample
            }
        }
        return last.keys.sorted().compactMap { start in
            guard let sample = last[start] else { return nil }
            return BatteryHistoryBucket(
                start: start,
                percent: sample.percent,
                isCharging: sample.isCharging,
                recordedAt: sample.recordedAt,
                sampleCount: counts[start] ?? 1
            )
        }
    }
}
