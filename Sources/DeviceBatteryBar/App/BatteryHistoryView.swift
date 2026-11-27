import SwiftUI
import Charts
import AppKit

/// Time window for the history chart.
enum HistoryRange: String, CaseIterable, Identifiable {
    case hours24 = "24 小时"
    case days7 = "7 天"
    case days30 = "30 天"

    var id: String { rawValue }

    var interval: TimeInterval {
        switch self {
        case .hours24: return 24 * 3600
        case .days7: return 7 * 24 * 3600
        case .days30: return 30 * 24 * 3600
        }
    }
}

/// Which series to draw.
enum HistoryDeviceFilter: String, CaseIterable, Identifiable {
    case both = "全部"
    case mouse = "鼠标"
    case keyboard = "键盘"

    var id: String { rawValue }

    var kind: DeviceKind? {
        switch self {
        case .both: return nil
        case .mouse: return .mouse
        case .keyboard: return .keyboard
        }
    }
}

struct BatteryHistoryView: View {
    @State private var range: HistoryRange = .days7
    @State private var filter: HistoryDeviceFilter = .both
    @State private var readings: [BatteryReading] = []

    private let store = BatteryHistoryStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("电量曲线")
                    .font(.title2.weight(.semibold))
                Spacer()
                Picker("设备", selection: $filter) {
                    ForEach(HistoryDeviceFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)
                Picker("范围", selection: $range) {
                    ForEach(HistoryRange.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                .frame(width: 110)
                Button("刷新") { reload() }
            }

            if readings.isEmpty {
                ContentUnavailableView(
                    "暂无历史数据",
                    systemImage: "chart.xyaxis.line",
                    description: Text("成功读取电量后会自动记录；无数据、未知读数以及异常骤降至 0% 不会写入。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Chart(readings) { sample in
                    LineMark(
                        x: .value("时间", sample.recordedAt),
                        y: .value("电量", sample.percent)
                    )
                    .foregroundStyle(by: .value("设备", seriesName(sample.device)))
                    .interpolationMethod(.linear)

                    PointMark(
                        x: .value("时间", sample.recordedAt),
                        y: .value("电量", sample.percent)
                    )
                    .foregroundStyle(by: .value("设备", seriesName(sample.device)))
                    .symbolSize(readings.count > 120 ? 0 : 18)
                }
                .chartForegroundStyleScale([
                    seriesName(.mouse): Color.blue,
                    seriesName(.keyboard): Color.orange
                ])
                .chartYScale(domain: 0...100)
                .chartYAxis {
                    AxisMarks(values: [0, 25, 50, 75, 100]) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let n = value.as(Int.self) {
                                Text("\(n)%")
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 6))
                }
                .chartLegend(position: .bottom, alignment: .leading)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Text(footerText)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(minWidth: 560, minHeight: 360)
        .onAppear { reload() }
        .onChange(of: range) { _, _ in reload() }
        .onChange(of: filter) { _, _ in reload() }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in
            reload()
        }
    }

    private var footerText: String {
        let count = readings.count
        let path = store.databasePath
        return "\(count) 个采样 · 数据库：\(path)"
    }

    private func seriesName(_ kind: DeviceKind) -> String {
        switch kind {
        case .mouse: return "鼠标"
        case .keyboard: return "键盘"
        }
    }

    private func reload() {
        let since = Date().addingTimeInterval(-range.interval)
        readings = store.readings(device: filter.kind, since: since)
    }
}

/// Helper used by the popover to open the history window and bring it forward.
enum BatteryHistoryWindow {
    static let id = "battery-history"

    @MainActor
    static func present(openWindow: OpenWindowAction) {
        openWindow(id: id)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            NSApp.activate(ignoringOtherApps: true)
            if let win = NSApp.windows.first(where: { $0.identifier?.rawValue == id })
                ?? NSApp.windows.first(where: { $0.title.contains("电量曲线") }) {
                win.makeKeyAndOrderFront(nil)
            }
        }
    }
}
