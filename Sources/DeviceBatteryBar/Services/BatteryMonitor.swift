import Foundation
import Combine

/// Owns the refresh loop and merges both device sources into one snapshot.
@MainActor
final class BatteryMonitor: ObservableObject {
    static let shared = BatteryMonitor()

    @Published private(set) var snapshot: BatterySnapshot
    @Published private(set) var lastUpdated: Date?

    private let nuphy = NuPhyBatteryService()
    private let notifier: NotificationService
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

    func refresh() async {
        async let keyboard = nuphy.read()
        let mouseOutcome = await Task.detached(priority: .utility) {
            LogitechBatteryService.read()
        }.value
        let kb = await keyboard

        // Persist raw successful readings before any carry-forward UI smoothing.
        recordHistory(mouse: mouseOutcome, keyboard: kb)

        let old = snapshot
        let newSnapshot = BatterySnapshot(mouse: mouseState(mouseOutcome), keyboard: holdingLastGood(kb))
        snapshot = newSnapshot
        lastUpdated = Date()
        notifier.evaluate(old: old, new: newSnapshot)
        debugDump(newSnapshot)
    }

    /// Store valid samples only. Nil / failed / absent / carried-forward values
    /// never reach the DB; `BatteryHistoryStore.shouldAccept` rejects glitchy 0%.
    private func recordHistory(mouse: LogitechReadOutcome, keyboard: DeviceState) {
        let store = BatteryHistoryStore.shared
        if case .device(let device) = mouse {
            store.record(
                device: .mouse,
                percent: device.percent,
                isCharging: device.isCharging
            )
        }
        // Keyboard: only a live Bluetooth percentage (1...100 already enforced
        // upstream). 2.4G/wired "online / unknown" and absent devices skip.
        if keyboard.isPresent,
           keyboard.connectionLabel == "蓝牙",
           let percent = keyboard.percent {
            store.record(
                device: .keyboard,
                percent: percent,
                isCharging: keyboard.isCharging
            )
        }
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
}
