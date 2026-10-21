import Foundation
import UserNotifications

/// Low-battery / full-battery notifications, honoring the settings toggle
/// and debounced to avoid spamming on every refresh.
@MainActor
final class NotificationService {
    /// Mirrors the `notificationsEnabled` key written by SettingsView's
    /// `@AppStorage` toggle.
    var notificationsEnabled: Bool {
        UserDefaults.standard.object(forKey: "notificationsEnabled") as? Bool ?? true
    }

    private var lastSnapshot: BatterySnapshot?
    private var lastLowAt: [DeviceKind: Date] = [:]
    private var lastFullAt: [DeviceKind: Date] = [:]
    private let center = UNUserNotificationCenter.current()
    private let pushService = PushNotificationService()

    private let lowThreshold = 20
    private let debounceInterval: TimeInterval = 15 * 60

    func requestAuthorization() {
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Compare successive snapshots and emit debounced transitions. Local
    /// notifications honor the `notificationsEnabled` toggle; Bark/Gotify pushes
    /// honor their own per-event toggles (independent of local notifications).
    func evaluate(old: BatterySnapshot, new: BatterySnapshot) {
        defer { lastSnapshot = new }
        guard lastSnapshot != nil else { return }

        evaluateDevice(kind: .mouse, old: old.mouse, new: new.mouse)
        evaluateDevice(kind: .keyboard, old: old.keyboard, new: new.keyboard)
    }

    private func evaluateDevice(kind: DeviceKind, old: DeviceState, new: DeviceState) {
        guard new.isPresent, let newPercent = new.percent else { return }

        // Low: crossing into <= threshold.
        if newPercent <= lowThreshold && (old.percent == nil || old.percent! > lowThreshold) {
            if debounce(&lastLowAt[kind], interval: debounceInterval) {
                if notificationsEnabled {
                    post(title: "\(new.name) 电量低", body: "当前电量 \(newPercent)%")
                }
                pushService.sendLowBattery(name: new.name, percent: newPercent)
            }
        }

        // Full: only after a genuine charging → 100% transition. Both paths require
        // the previous reading to be below 100 (this ignores transient "charging"
        // blips emitted when a device reconnects). Logitech additionally requires
        // that it was charging; NuPhy (BAS) reports no charging info.
        let reached100 = newPercent == 100
        let reachedFromBelow = old.percent != nil && old.percent! < 100
        let wasCharging = old.isCharging
        let shouldNotifyFull = reached100 && reachedFromBelow && (kind == .keyboard || wasCharging)

        if shouldNotifyFull, debounce(&lastFullAt[kind], interval: debounceInterval) {
            if notificationsEnabled {
                post(title: "\(new.name) 已充满", body: "电量 100%")
            }
            pushService.sendFullBattery(name: new.name)
        }
    }

    private func debounce(_ last: inout Date?, interval: TimeInterval) -> Bool {
        let now = Date()
        if let l = last, now.timeIntervalSince(l) < interval { return false }
        last = now
        return true
    }

    private func post(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        center.add(request)
    }
}
