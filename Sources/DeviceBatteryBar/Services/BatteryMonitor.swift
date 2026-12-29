import Foundation
import Combine
import BatteryHistory

/// Owns the refresh loop and merges both device sources into one snapshot.
@MainActor
final class BatteryMonitor: ObservableObject {
    static let shared = BatteryMonitor()

    @Published private(set) var snapshot: BatterySnapshot
    @Published private(set) var lastUpdated: Date?
    /// Bumped after a new history row is stored so the chart window can refresh.
    @Published private(set) var historyRevision: Int = 0

    private let nuphy = NuPhyBatteryService()
    private let notifier: NotificationService
    private let historyStore: BatteryHistoryStore?
    private var refreshTask: Task<Void, Never>?

    private static let normalInterval: TimeInterval = 60
    private static let powerSavingInterval: TimeInterval = 10 * 60

    /// How long a last-good Bluetooth percentage may stand in for a failed read.
    /// A keyboard's level moves slowly, and a single flaky read (a BLE gauge that
    /// answers 0 right after a fresh connection) must not turn the ring into "?".
    private static let carryForwardWindow: TimeInterval = 30 * 60
    private var lastGoodPercent: [DeviceKind: (percent: Int, at: Date)] = [:]

    /// Polling interval: 60s normally, 10 min in power-saving mode.
    private var pollingInterval: TimeInterval {
        UserDefaults.standard.bool(forKey: "lowFrequencyPolling")
            ? Self.powerSavingInterval : Self.normalInterval
    }

    init() {
        self.snapshot = BatterySnapshot(
            mouse: .absent(kind: .mouse, name: "罗技鼠标"),
            keyboard: .absent(kind: .keyboard, name: "NuPhy Node75 LP")
        )
        self.notifier = NotificationService()
        self.notifier.requestAuthorization()
        do {
            self.historyStore = try BatteryHistoryStore(databaseURL: BatteryHistoryStore.defaultDatabaseURL())
        } catch {
            self.historyStore = nil
            let line = "BatteryHistoryStore open failed: \(error)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
    }

    func start() {
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                // Re-read the interval each cycle so the setting takes effect.
                let interval = self?.pollingInterval ?? 60
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
    }

    func historySamples(kind: DeviceKind, from: Date, to: Date) -> [BatteryHistorySample] {
        (try? historyStore?.samples(deviceKind: kind.rawValue, from: from, to: to)) ?? []
    }

    private func requireHistoryStore() throws -> BatteryHistoryStore {
        guard let historyStore else {
            throw BatteryHistoryError.openFailed(BatteryHistoryStore.defaultDatabaseURL().path)
        }
        return historyStore
    }

    func historyOverview() throws -> HistoryOverview {
        let store = try requireHistoryStore()
        let mouse = try store.earliest(deviceKind: DeviceKind.mouse.rawValue)?.recordedAt
        let keyboard = try store.earliest(deviceKind: DeviceKind.keyboard.rawValue)?.recordedAt
        return HistoryOverview(
            earliest: [mouse, keyboard].compactMap { $0 }.min(),
            count: try store.totalCount()
        )
    }

    func historyReport(kind: DeviceKind, period: BatteryHistoryPeriod, size: BatteryHistoryBucketSize) throws -> BatteryHistoryReport {
        let store = try requireHistoryStore()
        let rows = try store.samples(deviceKind: kind.rawValue, period: period)
        let baseline = try store.previous(deviceKind: kind.rawValue, before: period.start)
        return BatteryHistoryAnalysis.report(samples: rows, baseline: baseline, period: period, size: size)
    }

    func latestHistory(kind: DeviceKind) throws -> BatteryHistorySample? {
        try requireHistoryStore().latest(deviceKind: kind.rawValue)
    }

    func backupHistory(to url: URL) throws {
        try requireHistoryStore().backup(to: url)
    }

    func refresh() async {
        async let keyboard = nuphy.read()
        let mouseOutcome = await Task.detached(priority: .utility) {
            LogitechBatteryService.read()
        }.value
        let kb = await keyboard

        let old = snapshot
        let newSnapshot = BatterySnapshot(mouse: mouseState(mouseOutcome), keyboard: holdingLastGood(kb))
        snapshot = newSnapshot
        lastUpdated = Date()
        // Record the fresh query results, never a carried-forward last-good value.
        recordHistory(mouse: mouseOutcome, keyboard: kb)
        notifier.evaluate(old: old, new: newSnapshot)
        debugDump(newSnapshot)
    }

/// Diagnostics only, off unless `DBB_DEBUG_STATE=1` is set in the
    /// environment: prints one line per refresh to stderr.
    private func debugDump(_ s: BatterySnapshot) {
        guard ProcessInfo.processInfo.environment["DBB_DEBUG_STATE"] != nil else { return }
        func fmt(_ d: DeviceState) -> String {
            let pct = d.percent.map { "\($0)%" } ?? "nil"
            return "\(d.kind.rawValue)=\(pct) present=\(d.isPresent) conn=\(d.connectionLabel) status=\(d.statusText ?? "-")"
        }
        let line = "[" + Self.stamp.string(from: Date()) + "] " + fmt(s.mouse) + " | " + fmt(s.keyboard) + "\n"
        FileHandle.standardError.write(Data(line.utf8))
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    /// Maps one OpenLogi outcome to the mouse row/ring. A failed read is shown
    /// as a cleared ring plus an explicit 「读取失败」 row — never as a stale
    /// percentage, so the failure is visible instead of silently papered over.
    private func mouseState(_ outcome: LogitechReadOutcome) -> DeviceState {
        switch outcome {
        case .device(let device):
            return DeviceState(
                kind: .mouse,
                name: device.name,
                percent: device.percent,
                isCharging: device.isCharging,
                isPresent: true,
                connectionLabel: "OpenLogi / Logi Bolt",
                statusText: device.status,
                warning: nil
            )

        case .noDevices:
            return .absent(kind: .mouse, name: "罗技鼠标")

        case .failed(let reason):
            // Present-but-unknown: gray track + "?" ring, and the popover says
            // exactly why there is no number.
            return DeviceState(
                kind: .mouse,
                name: "罗技鼠标",
                percent: nil,
                isCharging: false,
                isPresent: true,
                connectionLabel: "读取失败",
                statusText: nil,
                warning: reason
            )
        }
    }

    /// Remembers every valid reading, and substitutes the previous one when a
    /// fresh read comes back empty (0 is never a valid keyboard reading). Only
    /// applies to the Bluetooth path: 2.4G / wired legitimately report no level.
    private func holdingLastGood(_ state: DeviceState) -> DeviceState {
        let kind = state.kind

        guard state.isPresent, state.connectionLabel == "蓝牙" else {
            // Device gone, or a transport that has no battery reading at all.
            if !state.isPresent { lastGoodPercent[kind] = nil }
            return state
        }

        if let p = state.percent, (1...100).contains(p) {
            lastGoodPercent[kind] = (p, Date())
            return state
        }

        guard let last = lastGoodPercent[kind],
              Date().timeIntervalSince(last.at) <= Self.carryForwardWindow else {
            return state
        }

        var carried = state
        carried.percent = last.percent
        carried.statusText = "上次读数（本次读取失败）"
        return carried
    }

    /// Persist fresh poll results. Failed / missing / spurious-0% readings are
    /// skipped by `BatterySampleFilter`; a store error must not break polling.
    private func recordHistory(mouse outcome: LogitechReadOutcome, keyboard raw: DeviceState) {
        guard let historyStore else { return }
        var wrote = false

        switch outcome {
        case .device(let device):
            let proposal = BatterySampleProposal(
                deviceKind: DeviceKind.mouse.rawValue,
                deviceName: device.name,
                percent: device.percent,
                isCharging: device.isCharging,
                isPresent: true,
                isFreshReading: true
            )
            wrote = record(proposal, into: historyStore) || wrote
        case .noDevices, .failed:
            break
        }

        let keyboardProposal = BatterySampleProposal(
            deviceKind: raw.kind.rawValue,
            deviceName: raw.name,
            percent: raw.percent,
            isCharging: raw.isCharging,
            isPresent: raw.isPresent,
            isFreshReading: true
        )
        wrote = record(keyboardProposal, into: historyStore) || wrote
        if wrote {
            historyRevision += 1
        }
    }

    private func record(_ proposal: BatterySampleProposal, into store: BatteryHistoryStore) -> Bool {
        do {
            return try store.record(proposal) != nil
        } catch {
            let line = "BatteryHistoryStore record failed: \(error)\n"
            FileHandle.standardError.write(Data(line.utf8))
            return false
        }
    }
}

struct HistoryOverview {
    var earliest: Date?
    var count: Int
}
