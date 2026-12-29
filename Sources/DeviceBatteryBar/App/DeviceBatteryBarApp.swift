import SwiftUI
import AppKit
import DeviceBatteryCore

@main
@MainActor
struct DeviceBatteryBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var monitor = BatteryMonitor.shared

    var body: some Scene {
        MenuBarExtra {
            PopoverContentView()
                .environmentObject(monitor)
        } label: {
            MenuBarIcon(snapshot: monitor.snapshot)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(monitor)
        }

        Window("电量历史", id: "battery-history") {
            BatteryHistoryView()
                .environmentObject(monitor)
        }
        .defaultSize(width: 1000, height: 820)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        BatteryMonitor.shared.start()
    }
}
