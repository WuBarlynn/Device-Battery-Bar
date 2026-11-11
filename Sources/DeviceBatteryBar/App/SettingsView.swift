import SwiftUI
import ServiceManagement

struct SettingsView: View {
    @AppStorage("notificationsEnabled") private var notificationsEnabled = true
    @AppStorage("lowFrequencyPolling") private var lowFrequencyPolling = false
    @State private var launchAtLogin = false

    // Push notification settings (Bark / Gotify).
    @AppStorage(PushKeys.barkEnabled) private var barkEnabled = false
    @AppStorage(PushKeys.barkServerURL) private var barkServerURL = "https://api.day.app"
    @AppStorage(PushKeys.barkDeviceKey) private var barkDeviceKey = ""
    @AppStorage(PushKeys.barkIconURL) private var barkIconURL = ""
    @AppStorage(PushKeys.gotifyEnabled) private var gotifyEnabled = false
    @AppStorage(PushKeys.gotifyServerURL) private var gotifyServerURL = ""
    @AppStorage(PushKeys.gotifyAppToken) private var gotifyAppToken = ""
    @AppStorage(PushKeys.gotifyPriority) private var gotifyPriority = 5
    @AppStorage(PushKeys.lowBatteryEnabled) private var lowBatteryEnabled = true
    @AppStorage(PushKeys.fullBatteryEnabled) private var fullBatteryEnabled = true

    @State private var pushService = PushNotificationService()
    @State private var testResultMessage = ""
    @State private var showingTestResult = false

    var body: some View {
        Form {
            Section {
                Toggle("开机自启", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
                        setLaunchAtLogin(newValue)
                    }
                Toggle("本地通知（低电 / 充满）", isOn: $notificationsEnabled)
                Toggle("省电模式（低频轮询，每 10 分钟）", isOn: $lowFrequencyPolling)
            } header: {
                Text("通用")
            } footer: {
                Text("开启后电量刷新间隔从 60 秒放宽到 10 分钟，减少对设备/蓝牙的查询频率。")
            }

            Section {
                Toggle("低电量推送", isOn: $lowBatteryEnabled)
                Toggle("充满推送", isOn: $fullBatteryEnabled)
            } header: {
                Text("推送通知")
            } footer: {
                Text("键盘：先跌破 30% 进入低电观察，再掉到 20% 及以下才提醒；回到 30% 以上才重新生效。鼠标：跌破 20% 提醒。充满到 100% 也会提醒。")
            }

            Section {
                Toggle("启用 Bark", isOn: $barkEnabled)
                if barkEnabled {
                    TextField("服务器地址", text: $barkServerURL)
                    TextField("设备密钥", text: $barkDeviceKey)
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
            // Re-sync the toggle to the real state if the operation failed.
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}
