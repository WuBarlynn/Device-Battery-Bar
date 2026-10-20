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
    private let interval: TimeInterval
    private var refreshTask: Task<Void, Never>?

    init(interval: TimeInterval = 60) {
        self.interval = interval
        self.snapshot = BatterySnapshot(
            mouse: .absent(kind: .mouse, name: "罗技鼠标"),
            keyboard: .absent(kind: .keyboard, name: "NuPhy Node75 LP")
        )
        self.notifier = NotificationService()
        self.notifier.requestAuthorization()
    }

    func start() {
        guard refreshTask == nil else { return }
        let interval = self.interval
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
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
