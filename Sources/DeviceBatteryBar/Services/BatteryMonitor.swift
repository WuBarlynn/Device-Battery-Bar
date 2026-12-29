import Foundation
import Combine
import BatteryHistory
import DeviceBatteryCore

protocol KeyboardReading: Sendable {
    func read() async -> KeyboardReadResult
}

extension NuPhyBatteryService: KeyboardReading {}

/// Owns the refresh loop and merges both device sources into one snapshot.
@MainActor
final class BatteryMonitor: ObservableObject {
    static let shared = BatteryMonitor()

    @Published private(set) var snapshot: BatterySnapshot
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var isRefreshing = false
    /// Bumped after a new history row is stored so the chart window can refresh.
    @Published private(set) var historyRevision: Int = 0
    @Published private(set) var historyError: String?
    @Published private(set) var historyRecovered = false

    private let nuphy: any KeyboardReading
    private var logitech: LogitechBatteryService
    private let notifier: NotificationService
    private let historyStore: BatteryHistoryStore?
    private let historyQueue = DispatchQueue(label: "dev.a5580.devicebatterybar.history")
    private let clock: any Clock
    private var refreshTask: Task<Void, Never>?
    private var confirmationTask: Task<Void, Never>?
    private var refreshGeneration = 0
    private var inFlightRefresh: Task<Void, Never>?

    private static let normalInterval: TimeInterval = 60
    private static let powerSavingInterval: TimeInterval = 10 * 60
    private static let confirmationDelay: TimeInterval = 15

    private var lastGoodKeyboard: LastGoodKeyboardReading?
    private var lastGoodMouse: LastGoodMouseReading?
    private var lastKeyboardSampleID: String?
    private var lastMouseSampleID: String?
    private var confirmedMouseIdentity: String?

    private var pollingInterval: TimeInterval {
        UserDefaults.standard.bool(forKey: "lowFrequencyPolling")
            ? Self.powerSavingInterval : Self.normalInterval
    }

    init(
        nuphy: any KeyboardReading = NuPhyBatteryService(),
        logitech: LogitechBatteryService = LogitechBatteryService(),
        historyStore: BatteryHistoryStore? = nil,
        notifier: NotificationService? = nil,
        clock: any Clock = SystemClock(),
        openHistory: Bool = true
    ) {
        self.nuphy = nuphy
        self.logitech = logitech
        self.clock = clock
        self.snapshot = BatterySnapshot(
            mouse: .absent(kind: .mouse, name: "罗技鼠标"),
            keyboard: .absent(kind: .keyboard, name: "NuPhy Node75 LP")
        )
        self.notifier = notifier ?? NotificationService()
        self.notifier.requestAuthorization()

        if let historyStore {
            self.historyStore = historyStore
        } else if openHistory {
            do {
                self.historyStore = try BatteryHistoryStore(databaseURL: BatteryHistoryStore.defaultDatabaseURL())
            } catch {
                self.historyStore = nil
                self.historyError = "无法打开电量历史：\(error)"
            }
        } else {
            self.historyStore = nil
        }
        restoreBaselines()
    }

    func start() {
        guard refreshTask == nil else { return }
        refreshGeneration += 1
        let generation = refreshGeneration
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                guard self?.refreshGeneration == generation else { return }
                let interval = self?.pollingInterval ?? 60
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    func stop() {
        refreshGeneration += 1
        refreshTask?.cancel()
        refreshTask = nil
        confirmationTask?.cancel()
        confirmationTask = nil
        inFlightRefresh = nil
        isRefreshing = false
    }

    func historySamples(kind: DeviceKind, from: Date, to: Date) async -> [BatteryHistorySample] {
        (try? await withHistoryStore { store in
            try store.samples(deviceKind: kind.rawValue, from: from, to: to)
        }) ?? []
    }

    func historyOverview() async throws -> HistoryOverview {
        try await withHistoryStore { store in
            let mouse = try store.earliest(deviceKind: DeviceKind.mouse.rawValue)?.recordedAt
            let keyboard = try store.earliest(deviceKind: DeviceKind.keyboard.rawValue)?.recordedAt
            return HistoryOverview(
                earliest: [mouse, keyboard].compactMap { $0 }.min(),
                count: try store.totalCount()
            )
        }
    }

    func historyReport(kind: DeviceKind, period: BatteryHistoryPeriod, size: BatteryHistoryBucketSize) async throws -> BatteryHistoryReport {
        try await withHistoryStore { store in
            let rows = try store.samples(deviceKind: kind.rawValue, period: period)
            let baseline = try store.previous(deviceKind: kind.rawValue, before: period.start)
            return BatteryHistoryAnalysis.report(
                samples: rows,
                baseline: baseline,
                period: period,
                size: size,
                alreadySorted: true
            )
        }
    }

    func latestHistory(kind: DeviceKind) async throws -> BatteryHistorySample? {
        try await withHistoryStore { store in
            try store.latest(deviceKind: kind.rawValue)
        }
    }

    func backupHistory(to url: URL) async throws {
        try await withHistoryStore { store in
            try store.backup(to: url)
        }
    }

    func refresh() async {
        if let inFlightRefresh {
            await inFlightRefresh.value
            return
        }
        let generation = refreshGeneration
        let task = Task<Void, Never> { [weak self] in
            await self?.performRefresh(generation: generation)
        }
        inFlightRefresh = task
        isRefreshing = true
        await task.value
        if inFlightRefresh == task {
            inFlightRefresh = nil
            isRefreshing = false
        }
    }

    private func performRefresh(generation: Int) async {
        async let keyboard = nuphy.read()
        var service = logitech
        service.confirmedIdentity = confirmedMouseIdentity
        let mouseOutcome = await Task.detached(priority: .utility) {
            service.read()
        }.value
        let kb = await keyboard
        guard generation == refreshGeneration else { return }

        let now = clock.now
        let mouseResolved = MouseReadingPolicy.resolve(
            outcome: mouseOutcome,
            previous: lastGoodMouse,
            lastCommittedSampleID: lastMouseSampleID,
            now: now
        )
        let keyboardResolved = KeyboardReadingPolicy.resolve(
            result: kb,
            lastGood: lastGoodKeyboard,
            lastCommittedSampleID: lastKeyboardSampleID,
            now: now
        )

        lastGoodMouse = mouseResolved.lastGood
        lastGoodKeyboard = keyboardResolved.lastGood
        confirmedMouseIdentity = mouseResolved.confirmedIdentity
        logitech.confirmedIdentity = confirmedMouseIdentity

        let newSnapshot = BatterySnapshot(mouse: mouseResolved.state, keyboard: keyboardResolved.state)
        snapshot = newSnapshot
        lastUpdated = now
        recordHistory(
            mouse: mouseResolved.state,
            mouseShouldRecord: mouseResolved.shouldRecord,
            keyboard: keyboardResolved.state,
            keyboardShouldRecord: keyboardResolved.shouldRecord
        )
        notifier.evaluate(snapshot: newSnapshot, now: now, continuityLimit: pollingInterval * 2)
        if notifier.needsConfirmationRead {
            scheduleConfirmationRead()
        }
        debugDump(newSnapshot)
    }

    private func scheduleConfirmationRead() {
        confirmationTask?.cancel()
        confirmationTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.confirmationDelay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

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

    private func recordHistory(
        mouse: DeviceState,
        mouseShouldRecord: Bool,
        keyboard: DeviceState,
        keyboardShouldRecord: Bool
    ) {
        guard let historyStore else { return }
        var wrote = false
        var failed: String?

        if mouseShouldRecord {
            let proposal = BatterySampleProposal(
                deviceKind: DeviceKind.mouse.rawValue,
                deviceName: mouse.name,
                percent: mouse.percent,
                isCharging: mouse.isCharging,
                isPresent: mouse.isPresent,
                isFreshReading: mouse.freshness == .fresh,
                sampledAt: mouse.sampledAt,
                sampleID: mouse.sampleID
            )
            switch record(proposal, into: historyStore) {
            case .wrote:
                wrote = true
                lastMouseSampleID = mouse.sampleID
            case .skipped:
                break
            case .failed(let message):
                failed = message
            }
        }

        if keyboardShouldRecord {
            let proposal = BatterySampleProposal(
                deviceKind: keyboard.kind.rawValue,
                deviceName: keyboard.name,
                percent: keyboard.percent,
                isCharging: keyboard.isCharging,
                isPresent: keyboard.isPresent,
                isFreshReading: keyboard.freshness == .fresh,
                sampledAt: keyboard.sampledAt,
                sampleID: keyboard.sampleID
            )
            switch record(proposal, into: historyStore) {
            case .wrote:
                wrote = true
                lastKeyboardSampleID = keyboard.sampleID
            case .skipped:
                break
            case .failed(let message):
                failed = message
            }
        }

        if let failed {
            historyError = failed
            historyRecovered = false
        } else if historyError != nil {
            historyError = nil
            historyRecovered = true
        }
        if wrote {
            historyRevision += 1
        }
    }

    private enum RecordResult {
        case wrote
        case skipped
        case failed(String)
    }

    private func record(_ proposal: BatterySampleProposal, into store: BatteryHistoryStore) -> RecordResult {
        do {
            return try store.record(proposal, now: proposal.sampledAt ?? clock.now) != nil ? .wrote : .skipped
        } catch {
            return .failed("电量历史写入失败：\(error)")
        }
    }

    private func restoreBaselines() {
        guard let historyStore else { return }
        if let mouse = try? historyStore.latest(deviceKind: DeviceKind.mouse.rawValue) {
            lastGoodMouse = LastGoodMouseReading(
                identity: "name:\(mouse.deviceName.lowercased())",
                name: mouse.deviceName,
                percent: mouse.percent,
                sampledAt: mouse.recordedAt,
                isCharging: mouse.isCharging
            )
        }
        if let keyboard = try? historyStore.latest(deviceKind: DeviceKind.keyboard.rawValue) {
            lastGoodKeyboard = LastGoodKeyboardReading(
                identity: nil,
                name: keyboard.deviceName,
                percent: keyboard.percent,
                sampledAt: keyboard.recordedAt
            )
        }
    }

    private func withHistoryStore<T>(_ work: @escaping (BatteryHistoryStore) throws -> T) async throws -> T {
        guard let historyStore else {
            throw BatteryHistoryError.openFailed(BatteryHistoryStore.defaultDatabaseURL().path)
        }
        return try await withCheckedThrowingContinuation { continuation in
            historyQueue.async {
                do {
                    continuation.resume(returning: try work(historyStore))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

struct HistoryOverview: Sendable {
    var earliest: Date?
    var count: Int
}
