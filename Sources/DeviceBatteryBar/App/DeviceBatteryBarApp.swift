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
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        BatteryMonitor.shared.start()
    }
}
