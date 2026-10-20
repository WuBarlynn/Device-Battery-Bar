import Foundation

/// UserDefaults keys for push settings. Mirrored by `@AppStorage` in SettingsView.
enum PushKeys {
    static let barkEnabled = "push.barkEnabled"
    static let barkServerURL = "push.barkServerURL"
    static let barkDeviceKey = "push.barkDeviceKey"
    static let barkIconURL = "push.barkIconURL"
    static let gotifyEnabled = "push.gotifyEnabled"
    static let gotifyServerURL = "push.gotifyServerURL"
    static let gotifyAppToken = "push.gotifyAppToken"
    static let gotifyPriority = "push.gotifyPriority"
    static let lowBatteryEnabled = "push.lowBatteryEnabled"
    static let fullBatteryEnabled = "push.fullBatteryEnabled"
}

/// Sends push notifications to external Bark and Gotify servers for battery events.
final class PushNotificationService {
    private let defaults = UserDefaults.standard
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        session = URLSession(configuration: config)
    }

    // MARK: - Settings accessors

    private var barkEnabled: Bool { defaults.bool(forKey: PushKeys.barkEnabled) }
    private var barkServerURL: String {
        defaults.string(forKey: PushKeys.barkServerURL) ?? "https://api.day.app"
    }
    private var barkDeviceKey: String { defaults.string(forKey: PushKeys.barkDeviceKey) ?? "" }
    private var barkIconURL: String { defaults.string(forKey: PushKeys.barkIconURL) ?? "" }
    private var gotifyEnabled: Bool { defaults.bool(forKey: PushKeys.gotifyEnabled) }
    private var gotifyServerURL: String { defaults.string(forKey: PushKeys.gotifyServerURL) ?? "" }
    private var gotifyAppToken: String { defaults.string(forKey: PushKeys.gotifyAppToken) ?? "" }
    private var gotifyPriority: Int {
        let value = defaults.integer(forKey: PushKeys.gotifyPriority)
        return value == 0 ? 5 : value
    }
    private var lowBatteryEnabled: Bool {
        defaults.object(forKey: PushKeys.lowBatteryEnabled) == nil
            ? true
            : defaults.bool(forKey: PushKeys.lowBatteryEnabled)
    }
    private var fullBatteryEnabled: Bool {
        defaults.object(forKey: PushKeys.fullBatteryEnabled) == nil
            ? true
            : defaults.bool(forKey: PushKeys.fullBatteryEnabled)
    }

    // MARK: - Event triggers

    func sendLowBattery(name: String, percent: Int) {
        guard lowBatteryEnabled else { return }
        let title = "电量低"
        let body = "\(name)：\(percent)%"
        if barkEnabled { sendBark(title: title, body: body) }
        if gotifyEnabled { sendGotify(title: title, body: body) }
    }

    func sendFullBattery(name: String) {
        guard fullBatteryEnabled else { return }
        let title = "已充满"
        let body = "\(name)：100%"
        if barkEnabled { sendBark(title: title, body: body) }
        if gotifyEnabled { sendGotify(title: title, body: body) }
    }

    // MARK: - Test

    func sendTestBark(completion: ((Bool, String?) -> Void)? = nil) {
        sendBark(title: "Device Battery Bar 测试", body: "这是一条 Bark 测试推送", completion: completion)
    }

    func sendTestGotify(completion: ((Bool, String?) -> Void)? = nil) {
        sendGotify(title: "Device Battery Bar 测试", body: "这是一条 Gotify 测试推送", completion: completion)
    }

    // MARK: - Bark

    private func sendBark(title: String, body: String, completion: ((Bool, String?) -> Void)? = nil) {
        let serverURL = barkServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let deviceKey = barkDeviceKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !serverURL.isEmpty, !deviceKey.isEmpty else {
            completion?(false, "缺少 Bark 服务器地址或设备密钥")
            return
        }

        let base = serverURL.hasSuffix("/") ? String(serverURL.dropLast()) : serverURL
        let target = base.hasSuffix(deviceKey) ? base : "\(base)/\(deviceKey)"
        guard let url = URL(string: target) else {
            completion?(false, "Bark 服务器地址无效")
            return
        }

        var payload: [String: Any] = [
            "title": title,
            "body": body,
            "group": "DeviceBatteryBar",
            "isArchive": "1"
        ]
        let icon = barkIconURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !icon.isEmpty { payload["icon"] = icon }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        } catch {
            completion?(false, error.localizedDescription)
            return
        }

        session.dataTask(with: request) { _, response, error in
            if let error = error {
                completion?(false, error.localizedDescription)
            } else if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                completion?(true, nil)
            } else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                completion?(false, "HTTP \(code)")
            }
        }.resume()
    }

    // MARK: - Gotify

    private func sendGotify(title: String, body: String, completion: ((Bool, String?) -> Void)? = nil) {
        let serverURL = gotifyServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let appToken = gotifyAppToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !serverURL.isEmpty, !appToken.isEmpty else {
            completion?(false, "缺少 Gotify 服务器地址或应用 Token")
            return
        }

        let base = serverURL.hasSuffix("/") ? String(serverURL.dropLast()) : serverURL
        let target = base.hasSuffix("/message") ? base : "\(base)/message"
        guard let url = URL(string: target) else {
            completion?(false, "Gotify 服务器地址无效")
            return
        }

        let payload: [String: Any] = [
            "title": title,
            "message": body,
            "priority": gotifyPriority
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(appToken, forHTTPHeaderField: "X-Gotify-Key")
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        } catch {
            completion?(false, error.localizedDescription)
            return
        }

        session.dataTask(with: request) { _, response, error in
            if let error = error {
                completion?(false, error.localizedDescription)
            } else if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                completion?(true, nil)
            } else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                completion?(false, "HTTP \(code)")
            }
        }.resume()
    }
}
