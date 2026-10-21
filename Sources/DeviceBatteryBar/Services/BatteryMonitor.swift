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
        let mouse = await Task.detached(priority: .utility) {
            LogitechBatteryService.read()
        }.value
        let kb = await keyboard

        let old = snapshot
        let newSnapshot = BatterySnapshot(mouse: mouse, keyboard: kb)
        snapshot = newSnapshot
        lastUpdated = Date()
        notifier.evaluate(old: old, new: newSnapshot)
    }
}
