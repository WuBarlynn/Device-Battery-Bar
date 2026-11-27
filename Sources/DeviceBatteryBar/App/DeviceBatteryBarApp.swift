import SwiftUI
import AppKit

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

        Window("电量曲线", id: BatteryHistoryWindow.id) {
            BatteryHistoryView()
        }
        .defaultSize(width: 640, height: 420)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Housekeeping once per launch; recording itself is cheap.
        BatteryHistoryStore.shared.pruneOlderThan(days: 90)
        BatteryMonitor.shared.start()
    }
}
