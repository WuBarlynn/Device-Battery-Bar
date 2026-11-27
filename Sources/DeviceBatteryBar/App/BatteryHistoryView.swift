import SwiftUI
import Charts
import BatteryHistory

enum HistoryRange: String, CaseIterable, Identifiable {
    case hours24 = "近 24 小时"
    case days7 = "近 7 天"
    case days30 = "近 30 天"

    var id: String { rawValue }

    var interval: TimeInterval {
        switch self {
        case .hours24: return 24 * 60 * 60
        case .days7: return 7 * 24 * 60 * 60
        case .days30: return 30 * 24 * 60 * 60
        }
    }
}

struct BatteryHistoryView: View {
    @EnvironmentObject private var monitor: BatteryMonitor
    @State private var range: HistoryRange = .hours24

    var body: some View {
        let now = Date()
        let from = now.addingTimeInterval(-range.interval)
        // Bind the published revision so the charts refresh after a new poll is stored.
        let _ = monitor.historyRevision

        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("电量历史")
                    .font(.title2.bold())
                Spacer()
                Picker("范围", selection: $range) {
                    ForEach(HistoryRange.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 340)
            }

            deviceChart(
                title: "鼠标 · Logitech",
                samples: monitor.historySamples(kind: .mouse, from: from, to: now),
                color: .blue,
                from: from,
                to: now
            )
            deviceChart(
                title: "键盘 · NuPhy",
                samples: monitor.historySamples(kind: .keyboard, from: from, to: now),
                color: .orange,
                from: from,
                to: now
            )
        }
        .padding(16)
        .frame(minWidth: 560, idealWidth: 640, minHeight: 460, idealHeight: 520)
    }

    @ViewBuilder
    private func deviceChart(
        title: String,
        samples: [BatteryHistorySample],
        color: Color,
        from: Date,
        to: Date
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.headline)
            if samples.isEmpty {
                Text("暂无记录")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 150, alignment: .center)
            } else {
                Chart(samples) { sample in
                    LineMark(
                        x: .value("时间", sample.recordedAt),
                        y: .value("电量", sample.percent)
                    )
                    .foregroundStyle(color)
                    .interpolationMethod(.linear)
                    AreaMark(
                        x: .value("时间", sample.recordedAt),
                        y: .value("电量", sample.percent)
                    )
                    .foregroundStyle(color.opacity(0.14))
                    .interpolationMethod(.linear)
                    if samples.count == 1 {
                        PointMark(
                            x: .value("时间", sample.recordedAt),
                            y: .value("电量", sample.percent)
                        )
                        .foregroundStyle(color)
                    }
                }
                .chartYScale(domain: 0...100)
                .chartXScale(domain: from...to)
                .chartYAxis {
                    AxisMarks(values: [0, 25, 50, 75, 100]) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let percent = value.as(Int.self) {
                                Text("\(percent)%")
                            }
                        }
                    }
                }
                .frame(minHeight: 160)
            }
        }
    }
}
