import XCTest
import BatteryHistory

final class BatteryHistoryBucketingTests: XCTestCase {
    private var calendar: Calendar!

    override func setUp() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        cal.locale = Locale(identifier: "zh_CN")
        calendar = cal
    }

    func testHourBucketKeepsLastSampleAndOmitsEmptyHours() {
        let start = date(2026, 11, 27, 10, 0)
        let samples = [
            sample(id: 1, percent: 80, at: date(2026, 11, 27, 10, 5)),
            sample(id: 2, percent: 79, at: date(2026, 11, 27, 10, 55), charging: true),
            sample(id: 3, percent: 70, at: date(2026, 11, 27, 12, 10)),
        ]
        let buckets = BatteryHistoryBucketing.buckets(from: samples, size: .hour, calendar: calendar)
        XCTAssertEqual(buckets.map(\.start), [date(2026, 11, 27, 10, 0), date(2026, 11, 27, 12, 0)])
        XCTAssertEqual(buckets.map(\.percent), [79, 70])
        XCTAssertEqual(buckets[0].isCharging, true)
        XCTAssertEqual(buckets[0].sampleCount, 2)
        XCTAssertEqual(buckets[0].recordedAt, date(2026, 11, 27, 10, 55))
        // The 11:00 hour is a gap: no invented 0%.
        XCTAssertFalse(buckets.contains { $0.start == date(2026, 11, 27, 11, 0) })
        XCTAssertEqual(
            BatteryHistoryBucketing.startOfBucket(date(2026, 11, 27, 10, 55), size: .hour, calendar: calendar),
            start
        )
    }

    func testTieOnTimestampUsesHigherId() {
        let at = date(2026, 11, 27, 10, 30)
        let samples = [
            sample(id: 2, percent: 40, at: at),
            sample(id: 5, percent: 41, at: at),
            sample(id: 3, percent: 39, at: at),
        ]
        let buckets = BatteryHistoryBucketing.buckets(from: samples, size: .hour, calendar: calendar)
        XCTAssertEqual(buckets.map(\.percent), [41])
        XCTAssertEqual(buckets.first?.sampleCount, 3)
    }

    func testSixHourBucketsAlignToQuarterDays() {
        let samples = [
            sample(id: 1, percent: 90, at: date(2026, 11, 27, 5, 59)),
            sample(id: 2, percent: 88, at: date(2026, 11, 27, 6, 0)),
            sample(id: 3, percent: 85, at: date(2026, 11, 27, 11, 59)),
            sample(id: 4, percent: 84, at: date(2026, 11, 27, 12, 0)),
        ]
        let buckets = BatteryHistoryBucketing.buckets(from: samples, size: .sixHours, calendar: calendar)
        XCTAssertEqual(
            buckets.map(\.start),
            [date(2026, 11, 27, 0, 0), date(2026, 11, 27, 6, 0), date(2026, 11, 27, 12, 0)]
        )
        XCTAssertEqual(buckets.map(\.percent), [90, 85, 84])
    }

    func testDayBucketsAlignToStartOfLocalDay() {
        let samples = [
            sample(id: 1, percent: 50, at: date(2026, 11, 26, 23, 59)),
            sample(id: 2, percent: 40, at: date(2026, 11, 27, 0, 1)),
            sample(id: 3, percent: 35, at: date(2026, 11, 27, 22, 0)),
        ]
        let buckets = BatteryHistoryBucketing.buckets(from: samples, size: .day, calendar: calendar)
        XCTAssertEqual(buckets.map(\.start), [date(2026, 11, 26, 0, 0), date(2026, 11, 27, 0, 0)])
        XCTAssertEqual(buckets.map(\.percent), [50, 35])
    }

    func testUnsortedInputAndEmptyInput() {
        XCTAssertTrue(BatteryHistoryBucketing.buckets(from: [], size: .hour, calendar: calendar).isEmpty)
        let samples = [
            sample(id: 8, percent: 10, at: date(2026, 11, 27, 14, 40)),
            sample(id: 1, percent: 20, at: date(2026, 11, 27, 13, 10)),
        ]
        let buckets = BatteryHistoryBucketing.buckets(from: samples, size: .hour, calendar: calendar)
        XCTAssertEqual(buckets.map(\.percent), [20, 10])
    }

    func testBucketStartsCoverEachIntervalWithoutPassingEnd() {
        let from = date(2026, 11, 27, 10, 35)
        let toHour = date(2026, 11, 27, 13, 10)
        let hours = BatteryHistoryBucketing.bucketStarts(from: from, to: toHour, size: .hour, calendar: calendar)
        XCTAssertEqual(hours, [
            date(2026, 11, 27, 10, 0),
            date(2026, 11, 27, 11, 0),
            date(2026, 11, 27, 12, 0),
            date(2026, 11, 27, 13, 0),
        ])

        let fromDay = date(2026, 11, 27, 15, 0)
        let toDay = date(2026, 11, 29, 8, 0)
        let sixHours = BatteryHistoryBucketing.bucketStarts(from: fromDay, to: toDay, size: .sixHours, calendar: calendar)
        XCTAssertEqual(sixHours.first, date(2026, 11, 27, 12, 0))
        XCTAssertEqual(sixHours.last, date(2026, 11, 29, 6, 0))
        XCTAssertEqual(sixHours.count, 8)

        let days = BatteryHistoryBucketing.bucketStarts(
            from: date(2026, 11, 27, 15, 0),
            to: date(2026, 11, 29, 8, 0),
            size: .day,
            calendar: calendar
        )
        XCTAssertEqual(days, [date(2026, 11, 27, 0, 0), date(2026, 11, 28, 0, 0), date(2026, 11, 29, 0, 0)])
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min, second: 0))!
    }

    private func sample(id: Int64, percent: Int, at date: Date, charging: Bool = false) -> BatteryHistorySample {
        BatteryHistorySample(
            id: id,
            deviceKind: "mouse",
            deviceName: "MX Anywhere 3",
            percent: percent,
            isCharging: charging,
            recordedAt: date
        )
    }
}
