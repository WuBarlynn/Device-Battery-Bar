import SwiftUI
import AppKit
import DeviceBatteryCore

struct PopoverContentView: View {
    @EnvironmentObject private var monitor: BatteryMonitor
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Device Battery Bar")
                    .font(.headline)
                Spacer()
                if let t = monitor.lastUpdated {
                    Text(t, format: .dateTime.hour().minute())
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }

            DeviceRow(title: "鼠标 · Logitech", state: monitor.snapshot.mouse)
            Divider()
            DeviceRow(title: "键盘 · NuPhy", state: monitor.snapshot.keyboard)

            if monitor.snapshot.allAbsent {
                Text("无设备")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            Divider()

            HStack {
                Button(monitor.isRefreshing ? "刷新中…" : "刷新") {
                    Task { await monitor.refresh() }
                }
                .disabled(monitor.isRefreshing)
                .keyboardShortcut("r", modifiers: .command)
                Button("电量历史") { openHistoryWindow() }
                Button("设置…") { openSettingsWindow() }
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    /// Open the history chart and bring it forward. Menu-bar-only apps need an
    /// explicit activation or the window stays behind the current front app.
    private func openHistoryWindow() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "battery-history")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            NSApp.activate(ignoringOtherApps: true)
            let history = NSApp.windows.first {
                $0.identifier?.rawValue == "battery-history" || $0.title == "电量历史"
            }
            history?.makeKeyAndOrderFront(nil)
        }
    }

    /// Open Settings and bring its window to the front. A `LSUIElement` app is
    /// not activated by `openSettings()` alone, so the window lands behind others.
    private func openSettingsWindow() {
        let existing = Set(NSApp.windows.map { ObjectIdentifier($0) })
        NSApp.activate(ignoringOtherApps: true)
        openSettings()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            NSApp.activate(ignoringOtherApps: true)
            let settingsWindow = NSApp.windows.first { !existing.contains(ObjectIdentifier($0)) }
                ?? NSApp.windows.first { !$0.title.isEmpty && $0.canBecomeKey }
            settingsWindow?.makeKeyAndOrderFront(nil)
        }
    }
}

struct DeviceRow: View {
    let title: String
    let state: DeviceState

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(dotColor)
                .frame(width: 10, height: 10)
                .padding(.top, 4)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline)
                    .bold()

                if state.isPresent {
                    Text(state.name)
                        .font(.caption)
                        .foregroundColor(.secondary)

                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let p = state.percent {
                            Text("\(p)%")
                                .font(.system(size: 20, weight: .semibold, design: .rounded))
                                .foregroundColor(percentColor)
                        } else {
                            Text("?")
                                .font(.system(size: 18, weight: .semibold, design: .rounded))
                                .foregroundColor(.secondary)
                        }
                        Text(state.connectionLabel)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    if let st = state.statusText, !st.isEmpty {
                        Text(st)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    if let w = state.warning {
                        Text(w)
                            .font(.caption2)
                            .foregroundColor(.orange)
                    }
                } else {
                    Text("无设备")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Spacer()
        }
    }

    private var dotColor: Color {
        switch state.ringColor {
        case .blue: return .blue
        case .green: return .green
        case .yellow: return .yellow
        case .red: return .red
        case .gray: return .gray
        }
    }

    private var percentColor: Color {
        if let p = state.percent, p <= 20 { return .red }
        return .primary
    }
}
