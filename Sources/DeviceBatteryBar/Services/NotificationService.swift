import Foundation
import UserNotifications
import DeviceBatteryCore

/// Low-battery / full-battery notifications, honoring the settings toggle
/// and debounced to avoid spamming on every refresh.
@MainActor
final class NotificationService {
    var notificationsEnabled: Bool {
        UserDefaults.standard.object(forKey: "notificationsEnabled") as? Bool ?? true
    }

    private var engine = NotificationEngine()
    private let center = UNUserNotificationCenter.current()
    private let pushService: PushNotificationService
    private(set) var authorizationStatusText = "尚未检查"
    private(set) var lastDeliveryNotes: [String] = []

    var needsConfirmationRead: Bool { engine.needsConfirmationRead }

    init(pushService: PushNotificationService = PushNotificationService()) {
        self.pushService = pushService
    }

    func requestAuthorization() {
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            Task { @MainActor in
                if let error {
                    self?.authorizationStatusText = "授权失败：\(error.localizedDescription)"
                } else {
                    self?.authorizationStatusText = granted ? "已授权" : "未授权"
                }
            }
        }
        refreshAuthorizationStatus()
    }

    func refreshAuthorizationStatus() {
        center.getNotificationSettings { [weak self] settings in
            let text: String
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                text = "已授权"
            case .denied:
                text = "授权被拒"
            case .notDetermined:
                text = "尚未请求"
            @unknown default:
                text = "未知"
            }
            Task { @MainActor in
                self?.authorizationStatusText = text
            }
        }
    }

    func evaluate(snapshot: BatterySnapshot, now: Date, continuityLimit: TimeInterval) {
        engine.continuityLimit = continuityLimit
        let events = engine.evaluate(snapshot: snapshot, now: now)
        let flags = NotificationChannelFlags(
            localEnabled: notificationsEnabled,
            barkEnabled: pushService.barkEnabled,
            gotifyEnabled: pushService.gotifyEnabled,
            lowPushEnabled: pushService.lowBatteryEnabled,
            fullPushEnabled: pushService.fullBatteryEnabled
        )
        lastDeliveryNotes = []
        for plan in engine.plan(events: events, flags: flags) {
            dispatch(plan)
        }
    }

    private func dispatch(_ plan: NotificationDispatchPlan) {
        let event = plan.event
        let title: String
        let body: String
        switch event.alert {
        case .low:
            title = "\(event.name) 电量低"
            body = "当前电量 \(event.percent)%"
        case .full:
            title = "\(event.name) 已充满"
            body = "电量 100%"
        }

        if plan.sendLocal {
            post(title: title, body: body)
        } else if !notificationsEnabled {
            lastDeliveryNotes.append("本地通知已关闭")
        }

        if plan.sendBark {
            pushService.sendBark(title: title, body: body) { [weak self] success, error in
                Task { @MainActor in
                    self?.lastDeliveryNotes.append(success ? "Bark 已发送" : "Bark 失败：\(error ?? "未知错误")")
                }
            }
        }
        if plan.sendGotify {
            pushService.sendGotify(title: title, body: body) { [weak self] success, error in
                Task { @MainActor in
                    self?.lastDeliveryNotes.append(success ? "Gotify 已发送" : "Gotify 失败：\(error ?? "未知错误")")
                }
            }
        }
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
