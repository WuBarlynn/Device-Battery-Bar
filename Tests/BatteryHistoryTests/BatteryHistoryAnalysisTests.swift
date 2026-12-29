import XCTest
import SQLite3
import BatteryHistory

final class BatteryHistoryAnalysisTests: XCTestCase {
    private var calendar: Calendar!
    private var directory: URL!
    private let base = Date(timeIntervalSince1970: 1_767_225_600)

    override func setUpWithError() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        calendar = cal
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dbb-analysis-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func testLongRangeBucketSizesAndCalendarAlignment() {
        let now = date(2026, 12, 29, 13)
        let expected: [(BatteryHistoryRange, BatteryHistoryBucketSize)] = [
            (.hours24, .hour), (.days7, .sixHours), (.days30, .day),
            (.months3, .day), (.months6, .twoDays), (.year, .week)
        ]
        for (range, size) in expected {
            let p = BatteryHistoryPeriod.make(range: range, now: now, calendar: calendar)
            XCTAssertEqual(range.bucketSize(from: p.start, to: p.end), size)
        }
        XCTAssertEqual(BatteryHistoryPeriod.make(range: .months3, now: now, calendar: calendar).start,
                       date(2026, 9, 29, 13))
        XCTAssertEqual(BatteryHistoryPeriod.make(range: .months6, now: now, calendar: calendar).start,
                       date(2026, 6, 29, 13))
        XCTAssertEqual(BatteryHistoryPeriod.make(range: .year, now: now, calendar: calendar).start,
                       date(2025, 12, 29, 13))

        // 2026-12-29 is a Tuesday.
        XCTAssertEqual(start(now, .week), date(2026, 12, 28))
        XCTAssertEqual(start(date(2026, 12, 27, 23), .week), date(2026, 12, 21))
        XCTAssertEqual(start(now, .month), date(2026, 12, 1))
        XCTAssertEqual(start(now, .year), date(2026, 1, 1))
        let a = start(date(2026, 12, 29, 8), .twoDays)
        let b = BatteryHistoryBucketing.endOfBucket(a, size: .twoDays, calendar: calendar)
        XCTAssertEqual(b.timeIntervalSince(a), 2 * 86400)
        XCTAssertEqual(start(b, .twoDays), b)
        XCTAssertNotEqual(a, start(b, .twoDays))
        XCTAssertEqual(start(b.addingTimeInterval(-1), .twoDays), a)
    }

    func testAllHistoryAndNavigationBoundaries() {
        let now = date(2026, 12, 29, 13)
        let first = date(2025, 1, 1)
        let all = BatteryHistoryPeriod.make(range: .all, now: now, earliest: first, calendar: calendar)
        XCTAssertEqual(all.start, first)
        XCTAssertEqual(all.end, now)
        XCTAssertEqual(BatteryHistoryRange.all.bucketSize(from: all.start, to: all.end), .week)
        XCTAssertEqual(BatteryHistoryRange.all.bucketSize(from: date(2026, 12, 29), to: now), .hour)
        XCTAssertEqual(BatteryHistoryRange.all.bucketSize(from: date(2022, 1, 1), to: now), .month)
        XCTAssertEqual(BatteryHistoryRange.all.bucketSize(from: date(2010, 1, 1), to: now), .year)

        let current = BatteryHistoryPeriod.make(range: .days7, now: now, calendar: calendar)
        let previous = BatteryHistoryPeriod.make(range: .days7, historicalEnd: current.start, now: now, calendar: calendar)
        XCTAssertEqual(previous.end, current.start)
        XCTAssertFalse(previous.contains(current.start))
        XCTAssertTrue(current.contains(current.start))

        let february = BatteryHistoryPeriod.month(date(2024, 2, 18), now: now, calendar: calendar)
        XCTAssertEqual(february.start, date(2024, 2, 1))
        XCTAssertEqual(february.end, date(2024, 3, 1))
        let december = BatteryHistoryPeriod.month(now, now: now, calendar: calendar)
        XCTAssertEqual(december.end, now)
        XCTAssertTrue(december.endInclusive)
    }

    func testConsumptionExcludesExplicitCharging() {
        let samples = [
            s(1, 0, 80), s(2, 30, 70), s(3, 60, 75, true),
            s(4, 120, 90, true), s(5, 150, 95), s(6, 1440, 85)
        ]
        let r = analyze(samples, size: .hour)
        XCTAssertEqual(r.consumed, 20)
        XCTAssertEqual(r.gained, 25)
        XCTAssertEqual(r.charges.count, 1)
        XCTAssertEqual(r.charges[0].fromPercent, 70)
        XCTAssertEqual(r.charges[0].toPercent, 95)
        XCTAssertFalse(r.charges[0].isInferred)
        XCTAssertEqual(r.buckets.map(\.consumed), [10, 0, 0, 10])
        XCTAssertEqual(r.buckets.reduce(0) { $0 + $1.consumed }, r.consumed)
        XCTAssertEqual(r.averagePerDay ?? -1, 20, accuracy: 0.0001)
        XCTAssertEqual(r.averagePerHour ?? -1, 20.0 / 24, accuracy: 0.0001)
        XCTAssertEqual(r.daysPerFullCharge ?? -1, 5, accuracy: 0.0001)
        XCTAssertEqual(r.remainingDays(for: 80) ?? -1, 4, accuracy: 0.0001)
        // Empty hours split the chart into separate segments.
        XCTAssertEqual(Set(r.segments.values).count, 2)
    }

    func testInfersChargingWithoutFlagAcrossMissingTime() {
        let samples = [s(1, 0, 20), s(2, 60, 17), s(3, 600, 100), s(4, 660, 99)]
        let r = analyze(samples)
        XCTAssertEqual(r.consumed, 4)
        XCTAssertEqual(r.charges.count, 1)
        XCTAssertEqual(r.charges.first?.fromPercent, 17)
        XCTAssertEqual(r.charges.first?.toPercent, 100)
        XCTAssertEqual(r.charges.first?.isInferred, true)
        XCTAssertEqual(r.charges.first?.crossesGap, true)
        XCTAssertEqual(r.charges.first?.start, samples[1].recordedAt)
    }

    func testIgnoresSmallFluctuationsAndTransientRebound() {
        let values = [37, 36, 37, 36, 35, 36, 35, 33, 35, 33]
        let r = analyze(values.enumerated().map { s(Int64($0.offset + 1), Double($0.offset * 5), $0.element) })
        XCTAssertEqual(r.consumed, 4)
        XCTAssertTrue(r.charges.isEmpty)

        let mouse = analyze([s(1, 0, 30), s(2, 10, 25), s(3, 20, 30), s(4, 40, 25), s(5, 50, 20)])
        XCTAssertEqual(mouse.consumed, 10)
        XCTAssertTrue(mouse.charges.isEmpty)
    }

    func testSeparateGradualChargesAndOngoingCharge() {
        let samples = [
            s(1, 0, 40), s(2, 10, 41), s(3, 20, 43), s(4, 30, 46),
            s(5, 90, 44), s(6, 120, 42), s(7, 130, 42, true), s(8, 140, 50, true)
        ]
        let r = analyze(samples, inclusive: true)
        XCTAssertEqual(r.charges.map(\.fromPercent), [40, 42])
        XCTAssertEqual(r.charges.map(\.toPercent), [46, 50])
        XCTAssertEqual(r.charges.first?.start, samples[0].recordedAt)
        XCTAssertEqual(r.charges.last?.isOngoing, true)
        XCTAssertEqual(r.consumed, 4)
    }

    func testBaselineCountsBoundaryDropAndEmptyData() {
        let period = BatteryHistoryPeriod(start: base, end: base.addingTimeInterval(3600), endInclusive: false)
        let baseline = s(1, -10, 60)
        let r = BatteryHistoryAnalysis.report(
            samples: [s(2, 10, 55), s(3, 20, 50)],
            baseline: baseline, period: period, size: .hour, calendar: calendar
        )
        XCTAssertEqual(r.consumed, 10)
        XCTAssertEqual(r.sampleCount, 2)
        XCTAssertEqual(r.buckets.first?.consumed, 10)

        let empty = BatteryHistoryAnalysis.report(samples: [], baseline: baseline, period: period, size: .hour, calendar: calendar)
        XCTAssertTrue(empty.buckets.isEmpty)
        XCTAssertNil(empty.averagePerDay)
        let single = analyze([s(1, 0, 50)])
        XCTAssertNil(single.daysPerFullCharge)
    }

    func testMapsInferredAndFlaggedChargingIdenticallyAcrossAllRanges() {
        let start = date(2026, 12, 8)
        // Hourly readings over two days, with a gradual charge across midnight.
        let levels = Array(repeating: 30, count: 23) + [40, 50, 60, 60, 59, 58]
        func make(flagged: Bool) -> [BatteryHistorySample] {
            levels.enumerated().map { i, level in
                BatteryHistorySample(
                    id: Int64(i + 1), deviceKind: "keyboard", deviceName: "keyboard",
                    percent: level, isCharging: flagged && (23...25).contains(i),
                    recordedAt: start.addingTimeInterval(TimeInterval(i) * 3600 + 60)
                )
            }
        }
        let inferredSamples = make(flagged: false)
        let flaggedSamples = make(flagged: true)
        let now = start.addingTimeInterval(TimeInterval(levels.count) * 3600)

        for range in BatteryHistoryRange.allCases {
            let period = BatteryHistoryPeriod.make(range: range, now: now, earliest: start, calendar: calendar)
            let size = range.bucketSize(from: period.start, to: period.end)
            let inferred = BatteryHistoryAnalysis.report(samples: inferredSamples, period: period, size: size, calendar: calendar)
            let flagged = BatteryHistoryAnalysis.report(samples: flaggedSamples, period: period, size: size, calendar: calendar)
            XCTAssertEqual(inferred.charges.count, 1, range.rawValue)
            XCTAssertEqual(inferred.charges.first?.isInferred, true, range.rawValue)
            XCTAssertFalse(inferred.charging.isEmpty, range.rawValue)
            XCTAssertEqual(inferred.charging, flagged.charging, range.rawValue)
            XCTAssertEqual(inferred.charging.values.reduce(0) { $0 + $1.gained }, 30, range.rawValue)
            // A long-range bucket can contain the entire charge; its point and
            // background are then green even when there is no preceding bucket.
            let chargingBucketIndices = inferred.buckets.indices.filter {
                inferred.charging[inferred.buckets[$0].start] != nil
            }
            if chargingBucketIndices.contains(where: { $0 > 0 }) {
                XCTAssertTrue(inferred.chartSegments.contains { $0.isCharging }, range.rawValue)
            }
            for segment in inferred.chartSegments {
                XCTAssertEqual(segment.isCharging, inferred.charging[segment.to.start] != nil, range.rawValue)
            }
            XCTAssertEqual(
                inferred.chartSegments.map(\.isCharging),
                flagged.chartSegments.map(\.isCharging),
                range.rawValue
            )
        }
    }

    func testMarksEveryBucketInsideInferredChargeAndPreservesGaps() throws {
        // base is 2026-01-01 00:00 UTC = 08:00 in Shanghai.
        let samples = [
            s(1, 0, 20), s(2, 30, 30),
            s(3, 65, 40), s(4, 125, 50),
            s(5, 185, 49), s(6, 245, 47)
        ]
        let r = analyze(samples, size: .hour)
        let starts = r.buckets.map(\.start)
        XCTAssertEqual(starts.count, 5)
        XCTAssertEqual(Set(r.charging.keys), Set(starts.prefix(3)))
        XCTAssertEqual(r.charging[starts[0]]?.gained, 10)
        XCTAssertEqual(r.charging[starts[1]]?.gained, 10)
        XCTAssertEqual(r.charging[starts[2]]?.gained, 10)
        XCTAssertEqual(r.charging[starts[0]]?.label, "充电 +10%")
        XCTAssertEqual(r.chartSegments.map(\.isCharging), [true, true, false, false])
        XCTAssertTrue(r.buckets.allSatisfy { !$0.isCharging }, "Raw charging flags must not change")

        let gap = analyze([
            s(1, 0, 20), s(2, 300, 80), s(3, 360, 79)
        ], size: .hour)
        XCTAssertEqual(gap.buckets.count, 3)
        XCTAssertEqual(gap.charging.keys.sorted(), [gap.buckets[1].start])
        XCTAssertEqual(gap.charging[gap.buckets[1].start]?.gained, 60)
        // Preserve the existing gap; do not invent a continuous line across it.
        XCTAssertEqual(gap.chartSegments.count, 1)
        XCTAssertEqual(gap.chartSegments.first?.isCharging, false)

        let baseline = s(1, -600, 25)
        let period = BatteryHistoryPeriod(start: base, end: base.addingTimeInterval(7200), endInclusive: true)
        let carried = BatteryHistoryAnalysis.report(
            samples: [s(2, 5, 70), s(3, 10, 75)],
            baseline: baseline, period: period, size: .hour, calendar: calendar
        )
        let charge = try XCTUnwrap(carried.charging[carried.buckets[0].start])
        XCTAssertEqual(charge.gained, 50)
        XCTAssertTrue(charge.isOngoing)
        XCTAssertEqual(charge.label, "充电中 · +50%")
    }

    func testTransientReboundDoesNotMarkBucketsAsCharging() throws {
        let r = analyze([s(1, 0, 25), s(2, 10, 30), s(3, 30, 25), s(4, 70, 20)])
        XCTAssertTrue(r.charges.isEmpty)
        XCTAssertTrue(r.charging.isEmpty)
        XCTAssertFalse(r.chartSegments.contains { $0.isCharging })

        let initial = analyze([s(1, 0, 80, true), s(2, 10, 85, true), s(3, 70, 84)])
        XCTAssertEqual(initial.charging.keys.sorted(), [initial.buckets[0].start])
        XCTAssertEqual(initial.charging[initial.buckets[0].start]?.gained, 5)
    }

    func testOldRowsAreNeverPrunedAfterInsertOrReopen() throws {
        let url = directory.appendingPathComponent("history.sqlite")
        var store: BatteryHistoryStore? = try BatteryHistoryStore(databaseURL: url)
        let oldMouse = try store?.record(proposal("mouse", 80), now: base)
        let oldKeyboard = try store?.record(proposal("keyboard", 60), now: base)
        let later = base.addingTimeInterval(400 * 86400)
        _ = try store?.record(proposal("mouse", 0), now: base.addingTimeInterval(60)) // rejected glitch
        _ = try store?.record(proposal("mouse", 70), now: later)
        store = nil
        store = try BatteryHistoryStore(databaseURL: url)
        _ = try store?.record(proposal("keyboard", 50), now: later.addingTimeInterval(86400))

        XCTAssertEqual(try store?.totalCount(), 4)
        XCTAssertEqual(try store?.earliest(deviceKind: "mouse"), oldMouse)
        XCTAssertEqual(try store?.earliest(deviceKind: "keyboard"), oldKeyboard)
        let previous = try store?.previous(deviceKind: "mouse", before: later)
        XCTAssertEqual(previous?.percent, 80)
    }

    func testOpensLegacyDatabaseWithoutChangingRowsAndCreatesBackup() throws {
        let url = directory.appendingPathComponent("legacy.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        let sql = """
            CREATE TABLE battery_samples (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                device_kind TEXT NOT NULL,
                device_name TEXT NOT NULL,
                percent INTEGER NOT NULL,
                is_charging INTEGER NOT NULL DEFAULT 0,
                recorded_at REAL NOT NULL
            );
            INSERT INTO battery_samples VALUES (7, 'keyboard', 'Node 75', 55, 0, 1700000000);
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        let store = try BatteryHistoryStore(databaseURL: url)
        let legacy = try XCTUnwrap(store.earliest(deviceKind: "keyboard"))
        XCTAssertEqual(legacy.id, 7)
        XCTAssertEqual(legacy.percent, 55)
        let added = try store.record(proposal("keyboard", 54), now: base)
        XCTAssertEqual(added?.id, 8)

        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "PRAGMA journal_mode", -1, &stmt, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        XCTAssertEqual(String(cString: sqlite3_column_text(stmt, 0)), "wal")
        sqlite3_finalize(stmt)
        sqlite3_close(db)

        let backupURL = directory.appendingPathComponent("backup.sqlite")
        try store.backup(to: backupURL)
        _ = try store.record(proposal("keyboard", 53), now: base.addingTimeInterval(60))
        let backup = try BatteryHistoryStore(databaseURL: backupURL)
        XCTAssertEqual(try backup.totalCount(), 2)
        XCTAssertEqual(try backup.earliest(deviceKind: "keyboard"), legacy)
        try store.backup(to: backupURL)
        XCTAssertThrowsError(try store.backup(to: url))
        XCTAssertEqual(try store.totalCount(), 3)
    }

    private func analyze(_ samples: [BatteryHistorySample], size: BatteryHistoryBucketSize = .hour, inclusive: Bool = false) -> BatteryHistoryReport {
        let end = (samples.last?.recordedAt ?? base).addingTimeInterval(inclusive ? 0 : 1)
        return BatteryHistoryAnalysis.report(
            samples: samples,
            period: BatteryHistoryPeriod(start: base, end: end, endInclusive: inclusive),
            size: size, calendar: calendar
        )
    }

    private func s(_ id: Int64, _ minutes: Double, _ percent: Int, _ charging: Bool = false) -> BatteryHistorySample {
        BatteryHistorySample(id: id, deviceKind: "mouse", deviceName: "device", percent: percent,
                             isCharging: charging, recordedAt: base.addingTimeInterval(minutes * 60))
    }

    private func proposal(_ kind: String, _ percent: Int) -> BatterySampleProposal {
        BatterySampleProposal(deviceKind: kind, deviceName: kind, percent: percent,
                              isCharging: false, isPresent: true, isFreshReading: true)
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    private func start(_ d: Date, _ size: BatteryHistoryBucketSize) -> Date {
        BatteryHistoryBucketing.startOfBucket(d, size: size, calendar: calendar)
    }
}
