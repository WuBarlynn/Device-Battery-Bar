import XCTest
import BatteryHistory
import DeviceBatteryCore

final class USBEnumerationTests: XCTestCase {
    func testA01ReleasesEachHandleOnceAcrossPositionsAndRepeats() {
        final class Tracker: USBObjectLifetimeTracking {
            var retains: [UInt64: Int] = [:]
            var releases: [UInt64: Int] = [:]
            var reads: [UInt64] = []
            func didRetain(_ handle: UInt64) { retains[handle, default: 0] += 1 }
            func didRelease(_ handle: UInt64) { releases[handle, default: 0] += 1 }
            func didRead(_ handle: UInt64) { reads.append(handle) }
        }

        let layouts: [[Int?]] = [
            [],
            [0x2620],
            [0x1111, 0x2620],
            [0x2620, 0x1111],
            [0x1111, 0x2620, 0x2222],
            [0x1111, 0x2222, 0x2620]
        ]

        for _ in 0..<1000 {
            // Repeat the same layouts; assertions stay inside the loop.
            for layout in layouts {
                let tracker = Tracker()
                var index = 0
                let pids = USBEnumeration.collectProductIDs(
                    iteratorNext: {
                        defer { index += 1 }
                        return index < layout.count ? io_object_t(index + 1) : 0
                    },
                    readPID: { handle in
                        layout[Int(handle) - 1]
                    },
                    release: { _ in },
                    tracker: tracker
                )
                let expectedReads = layout.isEmpty ? [] : (1...layout.count).map { UInt64($0) }
                XCTAssertEqual(tracker.reads, expectedReads)
                for handle in expectedReads {
                    XCTAssertEqual(tracker.releases[handle], 1)
                }
                XCTAssertFalse(tracker.reads.contains(0))
                XCTAssertNil(tracker.releases[0])
                if layout.contains(0x2620) {
                    XCTAssertEqual(USBEnumeration.mode(from: pids), .normal)
                }
            }
        }
    }
}

final class ProcessRunnerTests: XCTestCase {
    func testA04TimeoutsAndLargeOutput() throws {
        let runner = POSIXProcessRunner()
        let bash = "/bin/bash"
        XCTAssertTrue(FileManager.default.fileExists(atPath: bash))

        let hang = runner.run([bash, "-c", "sleep 30"], timeout: 1.0, cleanupGrace: 1.0)
        XCTAssertEqual(hang?.timedOut, true)
        XCTAssertNil(hang?.leftoverPID)

        let closed = runner.run([bash, "-c", "exec 1>&- 2>&-; sleep 30"], timeout: 1.0, cleanupGrace: 1.0)
        XCTAssertEqual(closed?.timedOut, true)
        XCTAssertNil(closed?.leftoverPID)

        let big = runner.run([bash, "-c", "python3 -c 'print(\"A\"*200000)'"], timeout: 5, cleanupGrace: 1)
        XCTAssertEqual(big?.timedOut, false)
        XCTAssertEqual(big?.text.filter { $0 == "A" }.count, 200000)

        let ok = runner.run([bash, "-c", "echo hello"], timeout: 5, cleanupGrace: 1)
        XCTAssertEqual(ok?.timedOut, false)
        XCTAssertEqual(ok?.text.trimmingCharacters(in: .whitespacesAndNewlines), "hello")

        let next = runner.run([bash, "-c", "echo again"], timeout: 5, cleanupGrace: 1)
        XCTAssertEqual(next?.text.trimmingCharacters(in: .whitespacesAndNewlines), "again")
    }
}

final class LogitechParsingTests: XCTestCase {
    func testB04SelectionNeverPicksKnownNonMouse() {
        let keyboard = LogitechDevice(name: "Keys", wpid: "aaaa", kind: "keyboard", percent: 80, status: "good", isCharging: false)
        let mouse = LogitechDevice(name: "MX", wpid: "b037", kind: "mouse", percent: 40, status: "good", isCharging: false)
        XCTAssertNil(LogitechParsing.selectMouse(from: [keyboard], confirmedIdentity: nil))
        XCTAssertEqual(LogitechParsing.selectMouse(from: [keyboard, mouse], confirmedIdentity: nil)?.name, "MX")
        XCTAssertEqual(LogitechParsing.selectMouse(from: [mouse, mouse], confirmedIdentity: nil)?.wpid, "b037")
        let unknown = LogitechDevice(name: "Mystery", wpid: "cccc", kind: nil, percent: 50, status: nil, isCharging: false)
        XCTAssertNil(LogitechParsing.selectMouse(from: [unknown], confirmedIdentity: nil))
        XCTAssertEqual(LogitechParsing.selectMouse(from: [unknown], confirmedIdentity: unknown.identity)?.name, "Mystery")
    }

    func testB05RejectsOutOfRangeAndKeepsDischarging() {
        XCTAssertNil(LogitechParsing.parseJSON(#"{"ok":true,"data":{"inventory":"ready","devices":[{"name":"MX","kind":"mouse","battery":{"percentage":101,"status":"charging"}}]}}"#)?.devices.first)
        let discharging = LogitechParsing.parseList("MX Anywhere 3 (mouse, wpid=b037, battery=40% good (discharging))")
        XCTAssertEqual(discharging.first?.isCharging, false)
        let charging = LogitechParsing.parseList("MX Anywhere 3 (mouse, wpid=b037, battery=40% good (charging))")
        XCTAssertEqual(charging.first?.isCharging, true)
        XCTAssertTrue(LogitechParsing.parseList("MX (mouse, wpid=b037, battery=140%)").isEmpty)
    }

    func testA05FallbackAndMissingCLI() {
        final class ScriptedRunner: ProcessRunning, @unchecked Sendable {
            var calls: [[String]] = []
            var results: [ProcessResult]
            init(_ results: [ProcessResult]) { self.results = results }
            func run(_ args: [String], timeout: TimeInterval, cleanupGrace: TimeInterval) -> ProcessResult? {
                calls.append(args)
                return results.isEmpty ? nil : results.removeFirst()
            }
        }

        let jsonFailListOK = ScriptedRunner([
            ProcessResult(text: "", exitCode: 1, timedOut: false),
            ProcessResult(text: "MX Anywhere 3 (mouse, wpid=b037, battery=40% good)", exitCode: 0, timedOut: false)
        ])
        var service = LogitechBatteryService(executablePath: "/tmp/openlogi", runner: jsonFailListOK, fileExists: { _ in true })
        if case .device(let device) = service.read() {
            XCTAssertEqual(device.percent, 40)
        } else {
            XCTFail("expected mouse from list fallback")
        }
        XCTAssertEqual(jsonFailListOK.calls.count, 2)

        let bothTimeout = ScriptedRunner([
            ProcessResult(text: "", exitCode: -1, timedOut: true),
            ProcessResult(text: "", exitCode: -1, timedOut: true)
        ])
        service = LogitechBatteryService(executablePath: "/tmp/openlogi", runner: bothTimeout, fileExists: { _ in true })
        if case .failed(let reason) = service.read() {
            XCTAssertTrue(reason.contains("超时"))
        } else {
            XCTFail("expected combined timeout failure")
        }

        service = LogitechBatteryService(executablePath: "/missing/openlogi", runner: bothTimeout, fileExists: { _ in false })
        XCTAssertEqual(service.read(), .failed("未安装 OpenLogi"))

        let notReady = ScriptedRunner([
            ProcessResult(text: #"{"ok":true,"data":{"inventory":"starting","devices":[]}}"#, exitCode: 0, timedOut: false)
        ])
        service = LogitechBatteryService(executablePath: "/tmp/openlogi", runner: notReady, fileExists: { _ in true })
        if case .failed(let reason) = service.read() {
            XCTAssertTrue(reason.contains("未就绪"))
        } else {
            XCTFail("inventory not ready should be a read failure")
        }
    }
}

final class ReadingPolicyTests: XCTestCase {
    func testB01CacheDoesNotRewriteHistory() {
        let t0 = Date(timeIntervalSince1970: 1_735_000_000)
        let first = KeyboardReadResult(
            bluetooth: KeyboardBASSnapshot(identity: "kb", name: "Node", percent: 62, sampledAt: t0, sampleID: "s1", isCache: false, isConnected: true),
            usbMode: .normal
        )
        let resolved1 = KeyboardReadingPolicy.resolve(result: first, lastGood: nil, lastCommittedSampleID: nil, now: t0)
        XCTAssertTrue(resolved1.shouldRecord)
        XCTAssertEqual(resolved1.state.sampledAt, t0)

        let cached = KeyboardReadResult(
            bluetooth: KeyboardBASSnapshot(identity: "kb", name: "Node", percent: 62, sampledAt: t0, sampleID: "s1", isCache: true, isConnected: true),
            usbMode: .normal
        )
        let resolved2 = KeyboardReadingPolicy.resolve(result: cached, lastGood: resolved1.lastGood, lastCommittedSampleID: "s1", now: t0.addingTimeInterval(60))
        XCTAssertFalse(resolved2.shouldRecord)
        XCTAssertEqual(resolved2.state.sampledAt, t0)
        XCTAssertEqual(resolved2.state.freshness, .cached)

        let later = t0.addingTimeInterval(120)
        let independent = KeyboardReadResult(
            bluetooth: KeyboardBASSnapshot(identity: "kb", name: "Node", percent: 62, sampledAt: later, sampleID: "s2", isCache: false, isConnected: true),
            usbMode: .normal
        )
        let resolved3 = KeyboardReadingPolicy.resolve(result: independent, lastGood: resolved2.lastGood, lastCommittedSampleID: "s1", now: later)
        XCTAssertTrue(resolved3.shouldRecord)
        XCTAssertEqual(resolved3.state.sampledAt, later)
    }

    func testB02CarryForwardWindowAndDisconnect() {
        let t0 = Date(timeIntervalSince1970: 1_735_000_000)
        let last = LastGoodKeyboardReading(identity: "kb", name: "Node", percent: 62, sampledAt: t0)
        let failed = KeyboardReadResult(
            bluetooth: KeyboardBASSnapshot(identity: "kb", name: "Node", isConnected: true, readFailed: true),
            usbMode: nil
        )
        let within = KeyboardReadingPolicy.resolve(result: failed, lastGood: last, lastCommittedSampleID: "s1", now: t0.addingTimeInterval(29 * 60))
        XCTAssertEqual(within.state.percent, 62)
        XCTAssertEqual(within.state.freshness, .carriedForward)
        XCTAssertFalse(within.shouldRecord)

        let expired = KeyboardReadingPolicy.resolve(result: failed, lastGood: last, lastCommittedSampleID: "s1", now: t0.addingTimeInterval(31 * 60))
        XCTAssertNil(expired.state.percent)
        XCTAssertFalse(expired.shouldRecord)

        let disconnected = KeyboardReadResult(
            bluetooth: KeyboardBASSnapshot(isConnected: false, readFailed: true),
            usbMode: .normal
        )
        let cleared = KeyboardReadingPolicy.resolve(result: disconnected, lastGood: last, lastCommittedSampleID: "s1", now: t0.addingTimeInterval(60))
        XCTAssertNil(cleared.state.percent)
        XCTAssertEqual(cleared.state.connection, .receiverOnline)
        XCTAssertNil(cleared.lastGood)
    }

    func testB03USBPriorityWhenBluetoothMissing() {
        let ble = KeyboardReadResult(
            bluetooth: KeyboardBASSnapshot(identity: "kb", name: "Node", percent: 80, sampledAt: Date(), sampleID: "s", isConnected: true),
            usbMode: .normal
        )
        XCTAssertEqual(KeyboardReadingPolicy.resolve(result: ble, lastGood: nil, lastCommittedSampleID: nil, now: Date()).state.connection, .bluetooth)

        let receiver = KeyboardReadingPolicy.resolve(
            result: KeyboardReadResult(bluetooth: .disconnected, usbMode: .normal),
            lastGood: nil, lastCommittedSampleID: nil, now: Date()
        )
        XCTAssertEqual(receiver.state.connectionLabel, "2.4G（仅在线）")

        let wired = KeyboardReadingPolicy.resolve(
            result: KeyboardReadResult(bluetooth: .disconnected, usbMode: .wired),
            lastGood: nil, lastCommittedSampleID: nil, now: Date()
        )
        XCTAssertEqual(wired.state.connection, .wired)

        let none = KeyboardReadingPolicy.resolve(
            result: KeyboardReadResult(bluetooth: .disconnected, usbMode: nil),
            lastGood: nil, lastCommittedSampleID: nil, now: Date()
        )
        XCTAssertFalse(none.state.isPresent)

        let upgrader = KeyboardReadingPolicy.resolve(
            result: KeyboardReadResult(bluetooth: .disconnected, usbMode: .upgrader),
            lastGood: nil, lastCommittedSampleID: nil, now: Date()
        )
        XCTAssertEqual(upgrader.state.warning, "升级模式，请拔插接收器")
    }

    func testB05MouseZeroPolicy() {
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let previous = LastGoodMouseReading(identity: "wpid:b037", name: "MX", percent: 80, sampledAt: now.addingTimeInterval(-60), isCharging: false)
        let drop = MouseReadingPolicy.resolve(
            outcome: .device(LogitechDevice(name: "MX", wpid: "b037", kind: "mouse", percent: 0, status: nil, isCharging: false)),
            previous: previous,
            lastCommittedSampleID: nil,
            now: now
        )
        XCTAssertNil(drop.state.percent)
        XCTAssertFalse(drop.shouldRecord)
        XCTAssertEqual(drop.state.connection, .dataAnomaly)

        let previousLow = LastGoodMouseReading(identity: "wpid:b037", name: "MX", percent: 3, sampledAt: now.addingTimeInterval(-60), isCharging: false)
        let realZero = MouseReadingPolicy.resolve(
            outcome: .device(LogitechDevice(name: "MX", wpid: "b037", kind: "mouse", percent: 0, status: nil, isCharging: false)),
            previous: previousLow,
            lastCommittedSampleID: nil,
            now: now
        )
        XCTAssertEqual(realZero.state.percent, 0)
        XCTAssertTrue(realZero.shouldRecord)
    }
}

final class NotificationEngineTests: XCTestCase {
    private func state(
        kind: DeviceKind,
        percent: Int?,
        charging: Bool = false,
        freshness: ReadingFreshness = .fresh,
        at: Date,
        id: String,
        connection: DeviceConnection = .bluetooth
    ) -> DeviceState {
        DeviceState(
            kind: kind,
            name: kind == .mouse ? "MX" : "Node",
            percent: percent,
            isCharging: charging,
            isPresent: percent != nil || connection != .absent,
            connection: percent == nil && connection == .bluetooth ? .readFailed : connection,
            connectionLabel: "",
            statusText: nil,
            warning: nil,
            identity: kind.rawValue,
            sampledAt: percent == nil ? nil : at,
            sampleID: percent == nil ? nil : id,
            freshness: percent == nil ? .none : freshness
        )
    }

    private func snap(mouse: DeviceState, keyboard: DeviceState) -> BatterySnapshot {
        BatterySnapshot(mouse: mouse, keyboard: keyboard)
    }

    func testC01KeyboardTwoStageAndRearm() {
        var engine = NotificationEngine()
        let start = Date(timeIntervalSince1970: 1_735_000_000)
        let mouse = state(kind: .mouse, percent: 80, at: start, id: "m0", connection: .openLogi)
        let sequence = [35, 29, 20, 18, 21, 19, 30, 25, 20]
        var fired: [Int] = []
        for (i, percent) in sequence.enumerated() {
            let at = start.addingTimeInterval(TimeInterval(i) * 60)
            let events = engine.evaluate(
                snapshot: snap(mouse: mouse, keyboard: state(kind: .keyboard, percent: percent, at: at, id: "k\(i)")),
                now: at
            )
            if events.contains(where: { $0.alert == .low && $0.kind == .keyboard }) {
                fired.append(percent)
            }
        }
        XCTAssertEqual(fired, [20])

        let later = start.addingTimeInterval(20 * 60)
        _ = engine.evaluate(snapshot: snap(mouse: mouse, keyboard: state(kind: .keyboard, percent: 30, at: later, id: "k-rearm")), now: later)
        _ = engine.evaluate(snapshot: snap(mouse: mouse, keyboard: state(kind: .keyboard, percent: 25, at: later.addingTimeInterval(60), id: "k-arm2")), now: later.addingTimeInterval(60))
        let second = engine.evaluate(snapshot: snap(mouse: mouse, keyboard: state(kind: .keyboard, percent: 20, at: later.addingTimeInterval(16 * 60), id: "k-fire2")), now: later.addingTimeInterval(16 * 60))
        XCTAssertEqual(second.filter { $0.kind == .keyboard && $0.alert == .low }.count, 1)
    }

    func testC02DirectDropNeedsConfirmationAndCacheDoesNotConfirm() {
        var engine = NotificationEngine()
        let start = Date(timeIntervalSince1970: 1_735_100_000)
        let mouse = state(kind: .mouse, percent: 90, at: start, id: "m", connection: .openLogi)

        _ = engine.evaluate(snapshot: snap(mouse: mouse, keyboard: state(kind: .keyboard, percent: 35, at: start, id: "a")), now: start)
        let drop = engine.evaluate(snapshot: snap(mouse: mouse, keyboard: state(kind: .keyboard, percent: 18, at: start.addingTimeInterval(60), id: "b")), now: start.addingTimeInterval(60))
        XCTAssertTrue(drop.isEmpty)
        let recovered = engine.evaluate(snapshot: snap(mouse: mouse, keyboard: state(kind: .keyboard, percent: 36, at: start.addingTimeInterval(120), id: "c")), now: start.addingTimeInterval(120))
        XCTAssertTrue(recovered.isEmpty)

        var engine2 = NotificationEngine()
        _ = engine2.evaluate(snapshot: snap(mouse: mouse, keyboard: state(kind: .keyboard, percent: 35, at: start, id: "a2")), now: start)
        _ = engine2.evaluate(snapshot: snap(mouse: mouse, keyboard: state(kind: .keyboard, percent: 18, at: start.addingTimeInterval(60), id: "b2")), now: start.addingTimeInterval(60))
        let cache = engine2.evaluate(snapshot: snap(mouse: mouse, keyboard: state(kind: .keyboard, percent: 18, freshness: .cached, at: start.addingTimeInterval(60), id: "b2")), now: start.addingTimeInterval(90))
        XCTAssertTrue(cache.isEmpty)
        let confirm = engine2.evaluate(snapshot: snap(mouse: mouse, keyboard: state(kind: .keyboard, percent: 18, at: start.addingTimeInterval(120), id: "c2")), now: start.addingTimeInterval(120))
        XCTAssertEqual(confirm.filter { $0.alert == .low }.count, 1)

        var engine3 = NotificationEngine()
        _ = engine3.evaluate(snapshot: snap(mouse: mouse, keyboard: state(kind: .keyboard, percent: 18, at: start, id: "cold")), now: start)
        let coldConfirm = engine3.evaluate(snapshot: snap(mouse: mouse, keyboard: state(kind: .keyboard, percent: 18, at: start.addingTimeInterval(60), id: "cold2")), now: start.addingTimeInterval(60))
        XCTAssertEqual(coldConfirm.filter { $0.alert == .low }.count, 1)
    }

    func testC03MouseFailureDoesNotRefire() {
        var engine = NotificationEngine()
        let start = Date(timeIntervalSince1970: 1_735_200_000)
        let kb = state(kind: .keyboard, percent: 80, at: start, id: "k")
        _ = engine.evaluate(snapshot: snap(mouse: state(kind: .mouse, percent: 21, at: start, id: "m1", connection: .openLogi), keyboard: kb), now: start)
        let first = engine.evaluate(snapshot: snap(mouse: state(kind: .mouse, percent: 20, at: start.addingTimeInterval(60), id: "m2", connection: .openLogi), keyboard: kb), now: start.addingTimeInterval(60))
        XCTAssertEqual(first.filter { $0.kind == .mouse && $0.alert == .low }.count, 1)
        _ = engine.evaluate(snapshot: snap(mouse: state(kind: .mouse, percent: nil, at: start.addingTimeInterval(120), id: "fail", connection: .readFailed), keyboard: kb), now: start.addingTimeInterval(120))
        let again = engine.evaluate(snapshot: snap(mouse: state(kind: .mouse, percent: 19, at: start.addingTimeInterval(20 * 60), id: "m3", connection: .openLogi), keyboard: kb), now: start.addingTimeInterval(20 * 60))
        XCTAssertTrue(again.filter { $0.kind == .mouse && $0.alert == .low }.isEmpty)
        _ = engine.evaluate(snapshot: snap(mouse: state(kind: .mouse, percent: 21, at: start.addingTimeInterval(21 * 60), id: "m4", connection: .openLogi), keyboard: kb), now: start.addingTimeInterval(21 * 60))
        let second = engine.evaluate(snapshot: snap(mouse: state(kind: .mouse, percent: 20, at: start.addingTimeInterval(22 * 60), id: "m5", connection: .openLogi), keyboard: kb), now: start.addingTimeInterval(22 * 60))
        XCTAssertEqual(second.filter { $0.kind == .mouse && $0.alert == .low }.count, 1)
    }

    func testC04FullBatteryRules() {
        var engine = NotificationEngine(continuityLimit: 120)
        let start = Date(timeIntervalSince1970: 1_735_300_000)
        let kb = state(kind: .keyboard, percent: 50, at: start, id: "k0")
        _ = engine.evaluate(snapshot: snap(mouse: state(kind: .mouse, percent: 99, charging: true, at: start, id: "m0", connection: .openLogi), keyboard: kb), now: start)
        let mouseFull = engine.evaluate(snapshot: snap(mouse: state(kind: .mouse, percent: 100, charging: true, at: start.addingTimeInterval(60), id: "m1", connection: .openLogi), keyboard: kb), now: start.addingTimeInterval(60))
        XCTAssertEqual(mouseFull.filter { $0.alert == .full && $0.kind == .mouse }.count, 1)

        var engine2 = NotificationEngine(continuityLimit: 120)
        _ = engine2.evaluate(snapshot: snap(mouse: state(kind: .mouse, percent: 99, charging: false, at: start, id: "n0", connection: .openLogi), keyboard: kb), now: start)
        let notCharging = engine2.evaluate(snapshot: snap(mouse: state(kind: .mouse, percent: 100, charging: false, at: start.addingTimeInterval(60), id: "n1", connection: .openLogi), keyboard: kb), now: start.addingTimeInterval(60))
        XCTAssertTrue(notCharging.filter { $0.kind == .mouse && $0.alert == .full }.isEmpty)

        var engine3 = NotificationEngine(continuityLimit: 120)
        let mouse = state(kind: .mouse, percent: 80, at: start, id: "mm", connection: .openLogi)
        _ = engine3.evaluate(snapshot: snap(mouse: mouse, keyboard: state(kind: .keyboard, percent: 99, at: start, id: "kf0")), now: start)
        let kbFull = engine3.evaluate(snapshot: snap(mouse: mouse, keyboard: state(kind: .keyboard, percent: 100, at: start.addingTimeInterval(60), id: "kf1")), now: start.addingTimeInterval(60))
        XCTAssertEqual(kbFull.filter { $0.kind == .keyboard && $0.alert == .full }.count, 1)
        let repeatFull = engine3.evaluate(snapshot: snap(mouse: mouse, keyboard: state(kind: .keyboard, percent: 100, at: start.addingTimeInterval(120), id: "kf2")), now: start.addingTimeInterval(120))
        XCTAssertTrue(repeatFull.filter { $0.alert == .full }.isEmpty)

        var engine4 = NotificationEngine(continuityLimit: 120)
        _ = engine4.evaluate(snapshot: snap(mouse: mouse, keyboard: state(kind: .keyboard, percent: 90, at: start, id: "gap0")), now: start)
        let gapped = engine4.evaluate(snapshot: snap(mouse: mouse, keyboard: state(kind: .keyboard, percent: 100, at: start.addingTimeInterval(1000), id: "gap1")), now: start.addingTimeInterval(1000))
        XCTAssertTrue(gapped.filter { $0.alert == .full }.isEmpty)
    }

    func testC05DebounceBoundaryAndChannelFlags() {
        var engine = NotificationEngine()
        let start = Date(timeIntervalSince1970: 1_735_400_000)
        let kb = state(kind: .keyboard, percent: 80, at: start, id: "k")
        _ = engine.evaluate(snapshot: snap(mouse: state(kind: .mouse, percent: 21, at: start, id: "m0", connection: .openLogi), keyboard: kb), now: start)
        let first = engine.evaluate(snapshot: snap(mouse: state(kind: .mouse, percent: 20, at: start.addingTimeInterval(60), id: "m1", connection: .openLogi), keyboard: kb), now: start.addingTimeInterval(60))
        XCTAssertEqual(first.count, 1)
        _ = engine.evaluate(snapshot: snap(mouse: state(kind: .mouse, percent: 21, at: start.addingTimeInterval(120), id: "m2", connection: .openLogi), keyboard: kb), now: start.addingTimeInterval(120))
        let early = engine.evaluate(snapshot: snap(mouse: state(kind: .mouse, percent: 20, at: start.addingTimeInterval(60 + 14 * 60 + 59), id: "m3", connection: .openLogi), keyboard: kb), now: start.addingTimeInterval(60 + 14 * 60 + 59))
        XCTAssertTrue(early.isEmpty)
        _ = engine.evaluate(snapshot: snap(mouse: state(kind: .mouse, percent: 21, at: start.addingTimeInterval(60 + 15 * 60), id: "m4", connection: .openLogi), keyboard: kb), now: start.addingTimeInterval(60 + 15 * 60))
        let onTime = engine.evaluate(snapshot: snap(mouse: state(kind: .mouse, percent: 20, at: start.addingTimeInterval(60 + 16 * 60), id: "m5", connection: .openLogi), keyboard: kb), now: start.addingTimeInterval(60 + 16 * 60))
        XCTAssertEqual(onTime.count, 1)

        let flags = NotificationChannelFlags(localEnabled: false, barkEnabled: true, gotifyEnabled: false, lowPushEnabled: true, fullPushEnabled: false)
        let plan = engine.plan(events: onTime, flags: flags)
        XCTAssertEqual(plan.first?.sendLocal, false)
        XCTAssertEqual(plan.first?.sendBark, true)
        XCTAssertEqual(plan.first?.sendGotify, false)
    }
}

final class RefreshCoordinatorTests: XCTestCase {
    func testA03CoalescesAndDropsLateGeneration() async {
        let coordinator = RefreshCoordinator()
        actor Counter { var value = 0; func inc() { value += 1 } }
        let counter = Counter()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<10 {
                group.addTask {
                    _ = await coordinator.run {
                        await counter.inc()
                        try? await Task.sleep(nanoseconds: 50_000_000)
                    }
                }
            }
        }
        let started = await coordinator.startedRounds
        let committed = await coordinator.committedRounds
        let runs = await counter.value
        XCTAssertEqual(runs, 1)
        XCTAssertEqual(started, 1)
        XCTAssertEqual(committed, 1)

        await coordinator.stop()
        let owner = await coordinator.run { }
        let should = await coordinator.shouldCommit(owner)
        XCTAssertTrue(should)
    }
}

final class CredentialAndHistoryTests: XCTestCase {
    func testE01MigrationKeepsLegacyUntilReadbackMatches() {
        let defaults = UserDefaults(suiteName: "dbb-cred-\(UUID().uuidString)")!
        defaults.set("legacy-bark", forKey: CredentialAccount.barkDeviceKey.rawValue)
        defaults.set("legacy-gotify", forKey: CredentialAccount.gotifyAppToken.rawValue)
        let store = InMemorySecretStore()
        XCTAssertEqual(CredentialMigrator.migrate(defaults: defaults, store: store), .migrated)
        XCTAssertNil(defaults.string(forKey: CredentialAccount.barkDeviceKey.rawValue))
        XCTAssertEqual(try store.read(account: CredentialAccount.barkDeviceKey.rawValue), "legacy-bark")
        XCTAssertEqual(CredentialMigrator.migrate(defaults: defaults, store: store), .alreadyMigrated)

        let defaults2 = UserDefaults(suiteName: "dbb-cred-\(UUID().uuidString)")!
        defaults2.set("keep-me", forKey: CredentialAccount.barkDeviceKey.rawValue)
        let failing = InMemorySecretStore()
        failing.failWrites = true
        if case .keptLegacy = CredentialMigrator.migrate(defaults: defaults2, store: failing) {
            XCTAssertEqual(defaults2.string(forKey: CredentialAccount.barkDeviceKey.rawValue), "keep-me")
        } else {
            XCTFail("failed keychain must keep legacy values")
        }

        let defaults3 = UserDefaults(suiteName: "dbb-cred-\(UUID().uuidString)")!
        defaults3.set("abc", forKey: CredentialAccount.barkDeviceKey.rawValue)
        let mismatch = InMemorySecretStore()
        mismatch.corruptReadback = true
        if case .keptLegacy = CredentialMigrator.migrate(defaults: defaults3, store: mismatch) {
            XCTAssertEqual(defaults3.string(forKey: CredentialAccount.barkDeviceKey.rawValue), "abc")
        } else {
            XCTFail("readback mismatch must keep legacy values")
        }
    }

    func testD04LiveChargingAndConfidence() {
        let now = Date()
        XCTAssertFalse(HistoryPresentation.showsLiveCharging(
            lastSampleAt: now.addingTimeInterval(-3 * 3600),
            lastSampleCharging: true,
            inferredOngoing: true,
            deviceCurrentlyCharging: false,
            devicePresent: true,
            now: now
        ))
        var report = BatteryHistoryReport()
        report.duration = 2 * 3600
        report.sampleCount = 3
        XCTAssertEqual(HistoryPresentation.confidence(for: report), .insufficient)
        report.duration = 48 * 3600
        report.consumed = 10
        report.consumedAcrossGaps = 6
        XCTAssertEqual(HistoryPresentation.confidence(for: report), .low)
    }

    func testF01RingColors() {
        func color(_ percent: Int?, charging: Bool, present: Bool = true) -> RingColor {
            DeviceState(
                kind: .mouse, name: "MX", percent: percent, isCharging: charging, isPresent: present,
                connection: .openLogi, connectionLabel: "", statusText: nil, warning: nil
            ).ringColor
        }
        XCTAssertEqual(color(nil, charging: false), .gray)
        XCTAssertEqual(color(20, charging: false), .red)
        XCTAssertEqual(color(20, charging: true), .red)
        XCTAssertEqual(color(21, charging: false), .yellow)
        XCTAssertEqual(color(49, charging: false), .yellow)
        XCTAssertEqual(color(50, charging: false), .blue)
        XCTAssertEqual(color(100, charging: false), .green)
        XCTAssertEqual(color(80, charging: true), .green)
    }
}

final class HistoryStoreRegressionTests: XCTestCase {
    func testB01AndB06AndD06() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dbb-core-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.sqlite")
        let store = try BatteryHistoryStore(databaseURL: url)
        let t0 = Date(timeIntervalSince1970: 1_735_000_000)
        let first = BatterySampleProposal(deviceKind: "keyboard", deviceName: "Node", percent: 62, isCharging: false, isPresent: true, isFreshReading: true, sampledAt: t0, sampleID: "s1")
        XCTAssertNotNil(try store.record(first, now: t0))
        let cache = BatterySampleProposal(deviceKind: "keyboard", deviceName: "Node", percent: 62, isCharging: false, isPresent: true, isFreshReading: false, sampledAt: t0, sampleID: "s1")
        XCTAssertNil(try store.record(cache, now: t0.addingTimeInterval(60)))
        let later = BatterySampleProposal(deviceKind: "keyboard", deviceName: "Node", percent: 62, isCharging: false, isPresent: true, isFreshReading: true, sampledAt: t0.addingTimeInterval(120), sampleID: "s2")
        XCTAssertNotNil(try store.record(later, now: t0.addingTimeInterval(120)))
        let rows = try store.samples(deviceKind: "keyboard", from: t0.addingTimeInterval(-1), to: t0.addingTimeInterval(200))
        XCTAssertEqual(rows.map(\.recordedAt), [t0, t0.addingTimeInterval(120)])

        XCTAssertThrowsError(try store.backup(to: url))
        XCTAssertThrowsError(try store.backup(to: URL(fileURLWithPath: url.path + "-wal")))
        XCTAssertThrowsError(try store.backup(to: URL(fileURLWithPath: url.path + "-shm")))
        let backup = directory.appendingPathComponent("backup.sqlite")
        try store.backup(to: backup)
        let restored = try BatteryHistoryStore(databaseURL: backup)
        XCTAssertEqual(try restored.totalCount(), 2)
    }
}
