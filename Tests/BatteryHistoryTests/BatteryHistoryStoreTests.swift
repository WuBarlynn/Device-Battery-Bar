import XCTest
import BatteryHistory

final class BatteryHistoryStoreTests: XCTestCase {
    private var directory: URL!
    private var store: BatteryHistoryStore!
    private let now = Date(timeIntervalSince1970: 1_735_000_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dbb-history-tests-\(UUID().uuidString)", isDirectory: true)
        let db = directory.appendingPathComponent("battery-history.sqlite")
        store = try BatteryHistoryStore(databaseURL: db)
    }

    override func tearDownWithError() throws {
        store = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testWritesAndReadsFreshSample() throws {
        let written = try store.record(proposal(kind: "mouse", percent: 67, charging: true), now: now)
        XCTAssertEqual(written?.percent, 67)
        XCTAssertEqual(written?.isCharging, true)
        XCTAssertEqual(written?.deviceName, "MX Anywhere 3")

        let rows = try store.samples(deviceKind: "mouse", from: now.addingTimeInterval(-10), to: now.addingTimeInterval(10))
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].percent, 67)
        XCTAssertEqual(rows[0].isCharging, true)
        XCTAssertEqual(rows[0].recordedAt.timeIntervalSince1970, now.timeIntervalSince1970, accuracy: 0.001)
    }

    func testSkipsNilAndSpuriousZeroAndDoesNotWrite() throws {
        XCTAssertNil(try store.record(proposal(kind: "mouse", percent: nil), now: now))
        XCTAssertNil(try store.record(proposal(kind: "keyboard", percent: 0), now: now))
        _ = try store.record(proposal(kind: "mouse", percent: 80), now: now)
        XCTAssertNil(try store.record(proposal(kind: "mouse", percent: 0), now: now.addingTimeInterval(60)))

        XCTAssertEqual(try store.samples(deviceKind: "mouse", from: now.addingTimeInterval(-10), to: now.addingTimeInterval(120)).count, 1)
        XCTAssertTrue(try store.samples(deviceKind: "keyboard", from: now.addingTimeInterval(-10), to: now.addingTimeInterval(120)).isEmpty)
    }

    func testIsolatesDevicesAndUsesPreviousSampleForZeroFilter() throws {
        _ = try store.record(proposal(kind: "mouse", percent: 4), now: now)
        _ = try store.record(proposal(kind: "keyboard", percent: 55), now: now)
        let mouseZero = try store.record(proposal(kind: "mouse", percent: 0), now: now.addingTimeInterval(60))
        XCTAssertEqual(mouseZero?.percent, 0)
        XCTAssertNil(try store.record(proposal(kind: "keyboard", percent: 0), now: now.addingTimeInterval(60)))

        XCTAssertEqual(try store.samples(deviceKind: "mouse", from: now, to: now.addingTimeInterval(120)).map(\.percent), [4, 0])
        XCTAssertEqual(try store.samples(deviceKind: "keyboard", from: now, to: now.addingTimeInterval(120)).map(\.percent), [55])
        XCTAssertEqual(try store.latest(deviceKind: "mouse")?.percent, 0)
        XCTAssertEqual(try store.latest(deviceKind: "keyboard")?.percent, 55)
    }

    func testPersistsAcrossReopen() throws {
        _ = try store.record(proposal(kind: "keyboard", percent: 41), now: now)
        let url = store.databaseURL
        store = nil
        store = try BatteryHistoryStore(databaseURL: url)
        XCTAssertEqual(try store.latest(deviceKind: "keyboard")?.percent, 41)
    }

    private func proposal(kind: String, percent: Int?, charging: Bool = false) -> BatterySampleProposal {
        BatterySampleProposal(
            deviceKind: kind,
            deviceName: kind == "mouse" ? "MX Anywhere 3" : "NuPhy Node75 LP",
            percent: percent,
            isCharging: charging,
            isPresent: true,
            isFreshReading: true
        )
    }
}
