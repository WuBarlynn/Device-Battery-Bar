import XCTest
import BatteryHistory

final class BatterySampleFilterTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_735_000_000)

    func testSkipsNilPercent() {
        XCTAssertFalse(BatterySampleFilter.shouldRecord(proposal(percent: nil), previous: nil, now: now))
    }

    func testSkipsAbsentDevice() {
        var p = proposal(percent: 80)
        p.isPresent = false
        XCTAssertFalse(BatterySampleFilter.shouldRecord(p, previous: nil, now: now))
    }

    func testSkipsCarriedForwardReading() {
        var p = proposal(percent: 80)
        p.isFreshReading = false
        XCTAssertFalse(BatterySampleFilter.shouldRecord(p, previous: nil, now: now))
    }

    func testSkipsOutOfRangePercent() {
        XCTAssertFalse(BatterySampleFilter.shouldRecord(proposal(percent: -1), previous: nil, now: now))
        XCTAssertFalse(BatterySampleFilter.shouldRecord(proposal(percent: 101), previous: nil, now: now))
    }

    func testRecordsFreshKeyboardAndMousePercents() {
        XCTAssertTrue(BatterySampleFilter.shouldRecord(proposal(kind: "keyboard", percent: 1), previous: nil, now: now))
        XCTAssertTrue(BatterySampleFilter.shouldRecord(proposal(kind: "keyboard", percent: 100), previous: nil, now: now))
        XCTAssertTrue(BatterySampleFilter.shouldRecord(proposal(kind: "mouse", percent: 42), previous: nil, now: now))
    }

    func testNeverRecordsKeyboardZero() {
        let previous = sample(kind: "keyboard", percent: 2, at: now.addingTimeInterval(-60))
        XCTAssertFalse(BatterySampleFilter.shouldRecord(proposal(kind: "keyboard", percent: 0), previous: previous, now: now))
        XCTAssertFalse(BatterySampleFilter.shouldRecord(proposal(kind: "keyboard", percent: 0), previous: nil, now: now))
    }

    func testSkipsMouseZeroWithNoPreviousSample() {
        XCTAssertFalse(BatterySampleFilter.shouldRecord(proposal(kind: "mouse", percent: 0), previous: nil, now: now))
    }

    func testSkipsSpuriousMouseDropToZero() {
        let previous = sample(kind: "mouse", percent: 80, at: now.addingTimeInterval(-60))
        XCTAssertFalse(BatterySampleFilter.shouldRecord(proposal(kind: "mouse", percent: 0), previous: previous, now: now))
    }

    func testRecordsGradualMouseDischargeToZero() {
        let previous = sample(kind: "mouse", percent: 3, at: now.addingTimeInterval(-60))
        XCTAssertTrue(BatterySampleFilter.shouldRecord(proposal(kind: "mouse", percent: 0), previous: previous, now: now))
    }

    func testRecordsSubsequentMouseZeroAfterGenuineEmpty() {
        let previous = sample(kind: "mouse", percent: 0, at: now.addingTimeInterval(-60))
        XCTAssertTrue(BatterySampleFilter.shouldRecord(proposal(kind: "mouse", percent: 0), previous: previous, now: now))
    }

    func testAllowsMouseZeroAfterLongEnoughDrainWindow() {
        // 80% can reach 0 only after enough time under the 20%/hour + 5 slack cap.
        let tooSoon = sample(kind: "mouse", percent: 80, at: now.addingTimeInterval(-3 * 3600))
        XCTAssertFalse(BatterySampleFilter.shouldRecord(proposal(kind: "mouse", percent: 0), previous: tooSoon, now: now))
        let longEnough = sample(kind: "mouse", percent: 80, at: now.addingTimeInterval(-4 * 3600))
        XCTAssertTrue(BatterySampleFilter.shouldRecord(proposal(kind: "mouse", percent: 0), previous: longEnough, now: now))
    }

    private func proposal(kind: String = "mouse", percent: Int?) -> BatterySampleProposal {
        BatterySampleProposal(
            deviceKind: kind,
            deviceName: kind == "mouse" ? "MX Anywhere 3" : "NuPhy Node75 LP",
            percent: percent,
            isCharging: false,
            isPresent: true,
            isFreshReading: true
        )
    }

    private func sample(kind: String, percent: Int, at date: Date) -> BatteryHistorySample {
        BatteryHistorySample(
            id: 1,
            deviceKind: kind,
            deviceName: "device",
            percent: percent,
            isCharging: false,
            recordedAt: date
        )
    }
}
