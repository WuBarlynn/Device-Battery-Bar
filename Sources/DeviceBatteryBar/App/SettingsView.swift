import SwiftUI
import ServiceManagement
import UserNotifications
import DeviceBatteryCore

struct SettingsView: View {
    @EnvironmentObject private var monitor: BatteryMonitor
    @AppStorage("notificationsEnabled") private var notificationsEnabled = true
    @AppStorage("lowFrequencyPolling") private var lowFrequencyPolling = false
    @State private var launchAtLogin = false

    @AppStorage(PushKeys.barkEnabled) private var barkEnabled = false
    @AppStorage(PushKeys.barkServerURL) private var barkServerURL = "https://api.day.app"
    @State private var barkDeviceKey = ""
    @AppStorage(PushKeys.barkIconURL) private var barkIconURL = ""
    @AppStorage(PushKeys.gotifyEnabled) private var gotifyEnabled = false
    @AppStorage(PushKeys.gotifyServerURL) private var gotifyServerURL = ""
    @State private var gotifyAppToken = ""
    @AppStorage(PushKeys.gotifyPriority) private var gotifyPriority = 5
    @AppStorage(PushKeys.lowBatteryEnabled) private var lowBatteryEnabled = true
    @AppStorage(PushKeys.fullBatteryEnabled) private var fullBatteryEnabled = true

    @State private var pushService = PushNotificationService()
    @State private var testResultMessage = ""
    @State private var showingTestResult = false
    @State private var credentialMessage = ""
    @State private var notificationStatus = "尚未检查"
    private let secrets: SecretStoring = KeychainSecretStore()

    var body: some View {
        Form {
            Section {
                Toggle("开机自启", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
                        setLaunchAtLogin(newValue)
                    }
                Toggle("本地通知（低电 / 充满）", isOn: $notificationsEnabled)
                LabeledContent("系统通知授权", value: notificationStatus)
                Toggle("省电模式（低频轮询，每 10 分钟）", isOn: $lowFrequencyPolling)
            } header: {
                Text("通用")
            } footer: {
                Text("开启后电量刷新间隔从 60 秒放宽到 10 分钟，减少对设备/蓝牙的查询频率。本地通知开关关闭、系统授权被拒和投递失败会分别显示。")
            }

            Section {
                Toggle("低电量推送", isOn: $lowBatteryEnabled)
                Toggle("充满推送", isOn: $fullBatteryEnabled)
            } header: {
                Text("推送通知")
            } footer: {
                Text("键盘：先进入 21%–29% 观察区，再降到 20% 及以下才提醒；若从 30% 以上直接跌到 20% 或启动时已低电，需下一次独立读数仍低才确认。回到 30% 以上才重新生效。鼠标：从高于 20% 降到 20% 及以下提醒，启动时已低电也会复读确认。充满到 100% 也会提醒。")
            }

            Section {
                Toggle("启用 Bark", isOn: $barkEnabled)
                if barkEnabled {
                    TextField("服务器地址", text: $barkServerURL)
                    SecureField("设备密钥", text: $barkDeviceKey)
                        .onChange(of: barkDeviceKey) { _, newValue in
                            saveSecret(account: .barkDeviceKey, value: newValue)
                        }
                    TextField("图标 URL（可选）", text: $barkIconURL)
                    Button("发送测试") {
                        pushService.sendTestBark { success, error in
                            DispatchQueue.main.async {
                                testResultMessage = success ? "Bark 测试发送成功" : (error ?? "发送失败")
                                showingTestResult = true
                            }
                        }
                    }
                    .disabled(barkServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              barkDeviceKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: {
                Text("Bark")
            }

            Section {
                Toggle("启用 Gotify", isOn: $gotifyEnabled)
                if gotifyEnabled {
                    TextField("服务器地址", text: $gotifyServerURL)
                    SecureField("应用 Token", text: $gotifyAppToken)
                        .onChange(of: gotifyAppToken) { _, newValue in
                            saveSecret(account: .gotifyAppToken, value: newValue)
                        }
                    Picker("优先级", selection: $gotifyPriority) {
                        ForEach(1...10, id: \.self) { priority in
                            Text("\(priority)").tag(priority)
                        }
                    }
                    Button("发送测试") {
                        pushService.sendTestGotify { success, error in
                            DispatchQueue.main.async {
                                testResultMessage = success ? "Gotify 测试发送成功" : (error ?? "发送失败")
                                showingTestResult = true
                            }
                        }
                    }
                    .disabled(gotifyServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              gotifyAppToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: {
                Text("Gotify")
            } footer: {
                if !credentialMessage.isEmpty {
                    Text(credentialMessage)
                }
            }

            Section {
                LabeledContent("版本", value: appVersion)
                LabeledContent("罗技数据源", value: "OpenLogi（api devices / list）")
                LabeledContent("NuPhy 数据源", value: "CoreBluetooth BAS · USB 只读枚举")
            } header: {
                Text("关于")
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 460, idealWidth: 480)
        .onAppear {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            loadSecrets()
            refreshNotificationStatus()
        }
        .alert("推送测试", isPresented: $showingTestResult) {
            Button("好", role: .cancel) {}
        } message: {
            Text(testResultMessage)
        }
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }

    private func loadSecrets() {
        let result = CredentialMigrator.migrate(defaults: .standard, store: secrets)
        barkDeviceKey = (try? secrets.read(account: CredentialAccount.barkDeviceKey.rawValue)) ?? ""
        gotifyAppToken = (try? secrets.read(account: CredentialAccount.gotifyAppToken.rawValue)) ?? ""
        switch result {
        case .keptLegacy(let message):
            credentialMessage = message
        case .migrated, .alreadyMigrated:
            credentialMessage = ""
        }
    }

    private func saveSecret(account: CredentialAccount, value: String) {
        do {
            if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try secrets.delete(account: account.rawValue)
            } else {
                try secrets.write(account: account.rawValue, value: value)
                let readback = try secrets.read(account: account.rawValue)
                guard readback == value else {
                    credentialMessage = "钥匙串回读不一致，请重试"
                    return
                }
            }
            credentialMessage = ""
        } catch {
            credentialMessage = "无法写入钥匙串，原配置未改动"
        }
    }

    private func refreshNotificationStatus() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let text: String
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral: text = "已授权"
            case .denied: text = "授权被拒"
            case .notDetermined: text = "尚未请求"
            @unknown default: text = "未知"
            }
            DispatchQueue.main.async { notificationStatus = text }
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
            }
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}
