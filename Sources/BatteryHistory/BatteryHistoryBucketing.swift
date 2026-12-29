import Foundation

/// One display point: the last reading in a calendar-aligned time bucket.
public struct BatteryHistoryBucket: Equatable, Identifiable, Sendable {
    public var id: Date { start }
    public var start: Date
    public var percent: Int
    public var isCharging: Bool
    public var recordedAt: Date
    public var sampleCount: Int
    public var consumed: Int
    public var minimum: Int
    public var maximum: Int

    public init(
        start: Date,
        percent: Int,
        isCharging: Bool,
        recordedAt: Date,
        sampleCount: Int,
        consumed: Int = 0,
        minimum: Int? = nil,
        maximum: Int? = nil
    ) {
        self.start = start
        self.percent = percent
        self.isCharging = isCharging
        self.recordedAt = recordedAt
        self.sampleCount = sampleCount
        self.consumed = consumed
        self.minimum = minimum ?? percent
        self.maximum = maximum ?? percent
    }
}

public enum BatteryHistoryBucketSize: Equatable, Sendable {
    case hour
    case sixHours
    case day
    case twoDays
    case week
    case month
    case year

    public var label: String {
        switch self {
        case .hour: return "每小时"
        case .sixHours: return "每 6 小时"
        case .day: return "每天"
        case .twoDays: return "每 2 天"
        case .week: return "每周"
        case .month: return "每月"
        case .year: return "每年"
        }
    }
}

/// Aggregates raw samples for display only; stored samples are never changed.
/// Empty buckets are omitted, and the chart leaves a gap between segments.
public enum BatteryHistoryBucketing {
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
            return calendar.date(from: comps) ?? date
        case .day:
            return calendar.startOfDay(for: date)
        case .twoDays:
            let day = calendar.startOfDay(for: date)
            guard let anchor = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1)),
                  let days = calendar.dateComponents([.day], from: anchor, to: day).day else { return day }
            let offset = (days % 2 + 2) % 2
            return calendar.date(byAdding: .day, value: -offset, to: day) ?? day
        case .week:
            // Weeks start on Monday.
            let day = calendar.startOfDay(for: date)
            let weekday = calendar.component(.weekday, from: day)
            let offset = (weekday + 5) % 7
            return calendar.date(byAdding: .day, value: -offset, to: day) ?? day
        case .month:
            return calendar.dateInterval(of: .month, for: date)?.start ?? date
        case .year:
            return calendar.dateInterval(of: .year, for: date)?.start ?? date
        }
    }

    public static func date(byAddingBuckets value: Int, to start: Date, size: BatteryHistoryBucketSize, calendar: Calendar = .current) -> Date? {
        switch size {
        case .hour: return calendar.date(byAdding: .hour, value: value, to: start)
        case .sixHours: return calendar.date(byAdding: .hour, value: value * 6, to: start)
        case .day: return calendar.date(byAdding: .day, value: value, to: start)
        case .twoDays: return calendar.date(byAdding: .day, value: value * 2, to: start)
        case .week: return calendar.date(byAdding: .day, value: value * 7, to: start)
        case .month: return calendar.date(byAdding: .month, value: value, to: start)
        case .year: return calendar.date(byAdding: .year, value: value, to: start)
        }
    }

    public static func endOfBucket(_ start: Date, size: BatteryHistoryBucketSize, calendar: Calendar = .current) -> Date {
        date(byAddingBuckets: 1, to: start, size: size, calendar: calendar) ?? start.addingTimeInterval(3600)
    }

    public static func bucketStarts(
        from: Date,
        to: Date,
        size: BatteryHistoryBucketSize,
        calendar: Calendar = .current
    ) -> [Date] {
        var starts: [Date] = []
        var current = startOfBucket(from, size: size, calendar: calendar)
        for _ in 0..<10000 {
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
        var result: [Date: BatteryHistoryBucket] = [:]
        var ids: [Date: Int64] = [:]
        var cache = BucketCache(size: size, calendar: calendar)
        for sample in samples {
            let start = cache.start(sample.recordedAt)
            if var existing = result[start] {
                existing.sampleCount += 1
                existing.minimum = min(existing.minimum, sample.percent)
                existing.maximum = max(existing.maximum, sample.percent)
                if sample.recordedAt > existing.recordedAt
                    || (sample.recordedAt == existing.recordedAt && sample.id > (ids[start] ?? Int64.min)) {
                    existing.percent = sample.percent
                    existing.isCharging = sample.isCharging
                    existing.recordedAt = sample.recordedAt
                    ids[start] = sample.id
                }
                result[start] = existing
            } else {
                result[start] = BatteryHistoryBucket(
                    start: start,
                    percent: sample.percent,
                    isCharging: sample.isCharging,
                    recordedAt: sample.recordedAt,
                    sampleCount: 1
                )
                ids[start] = sample.id
            }
        }
        return result.values.sorted { $0.start < $1.start }
    }
}

/// Consecutive polls are usually in the same bucket; avoid repeated calendar work.
struct BucketCache {
    let size: BatteryHistoryBucketSize
    let calendar: Calendar
    private var cachedStart: Date?
    private var cachedEnd: Date = .distantPast

    init(size: BatteryHistoryBucketSize, calendar: Calendar) {
        self.size = size
        self.calendar = calendar
    }

    mutating func start(_ date: Date) -> Date {
        if let cachedStart, date >= cachedStart, date < cachedEnd { return cachedStart }
        let start = BatteryHistoryBucketing.startOfBucket(date, size: size, calendar: calendar)
        cachedStart = start
        cachedEnd = BatteryHistoryBucketing.endOfBucket(start, size: size, calendar: calendar)
        return start
    }
}

public enum BatteryHistoryRange: String, CaseIterable, Identifiable, Sendable {
    case hours24 = "24 小时"
    case days7 = "7 天"
    case days30 = "30 天"
    case months3 = "3 个月"
    case months6 = "6 个月"
    case year = "1 年"
    case all = "全部"

    public var id: String { rawValue }

    public func shifted(_ date: Date, by count: Int, calendar: Calendar = .current) -> Date {
        switch self {
        case .hours24: return date.addingTimeInterval(TimeInterval(count) * 24 * 3600)
        case .days7: return calendar.date(byAdding: .day, value: 7 * count, to: date) ?? date
        case .days30: return calendar.date(byAdding: .day, value: 30 * count, to: date) ?? date
        case .months3: return calendar.date(byAdding: .month, value: 3 * count, to: date) ?? date
        case .months6: return calendar.date(byAdding: .month, value: 6 * count, to: date) ?? date
        case .year: return calendar.date(byAdding: .year, value: count, to: date) ?? date
        case .all: return date
        }
    }

    public func bucketSize(from: Date, to: Date) -> BatteryHistoryBucketSize {
        switch self {
        case .hours24: return .hour
        case .days7: return .sixHours
        case .days30, .months3: return .day
        case .months6: return .twoDays
        case .year: return .week
        case .all:
            let days = to.timeIntervalSince(from) / 86400
            if days <= 1 { return .hour }
            if days <= 7 { return .sixHours }
            if days <= 100 { return .day }
            if days <= 200 { return .twoDays }
            if days <= 730 { return .week }
            if days <= 3650 { return .month }
            return .year
        }
    }
}

/// A displayed time window. Historical windows exclude their end so adjacent
/// windows never count the same reading twice.
public struct BatteryHistoryPeriod: Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var endInclusive: Bool

    public init(start: Date, end: Date, endInclusive: Bool) {
        self.start = start
        self.end = end
        self.endInclusive = endInclusive
    }

    public func contains(_ date: Date) -> Bool {
        date >= start && (endInclusive ? date <= end : date < end)
    }

    public static func make(
        range: BatteryHistoryRange,
        historicalEnd: Date? = nil,
        now: Date = Date(),
        earliest: Date? = nil,
        calendar: Calendar = .current
    ) -> BatteryHistoryPeriod {
        if range == .all {
            let start = min(earliest ?? now, now)
            return BatteryHistoryPeriod(start: start, end: now, endInclusive: true)
        }
        let end = min(historicalEnd ?? now, now)
        var start = range.shifted(end, by: -1, calendar: calendar)
        if start >= end { start = end.addingTimeInterval(-3600) }
        return BatteryHistoryPeriod(start: start, end: end, endInclusive: end >= now)
    }

    public static func month(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> BatteryHistoryPeriod {
        let start = calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .month, value: 1, to: start) ?? start.addingTimeInterval(31 * 86400)
        if end > now {
            return BatteryHistoryPeriod(start: start, end: max(start, now), endInclusive: true)
        }
        return BatteryHistoryPeriod(start: start, end: end, endInclusive: false)
    }
}
