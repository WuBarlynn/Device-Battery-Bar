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

    var bucketSize: BatteryHistoryBucketSize {
        switch self {
        case .hours24: return .hour
        case .days7: return .sixHours
        case .days30: return .day
        }
    }
}

struct BatteryHistoryView: View {
    @EnvironmentObject private var monitor: BatteryMonitor
    @State private var range: HistoryRange = .hours24

    var body: some View {
        let now = Date()
        let from = now.addingTimeInterval(-range.interval)
        let calendar = Calendar.current
        let domainStart = BatteryHistoryBucketing.startOfBucket(from, size: range.bucketSize, calendar: calendar)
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

            Text("各点为该时段最后一次读数（24 小时每小时、7 天每 6 小时、30 天每天）；空时段留空，不记为 0%。指针移到点上可查看百分比。")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            DeviceHistoryChart(
                title: "鼠标 · Logitech",
                buckets: BatteryHistoryBucketing.buckets(
                    from: monitor.historySamples(kind: .mouse, from: from, to: now),
                    size: range.bucketSize,
                    calendar: calendar
                ),
                color: .blue,
                range: range,
                domainStart: domainStart,
                domainEnd: now,
                calendar: calendar
            )
            DeviceHistoryChart(
                title: "键盘 · NuPhy",
                buckets: BatteryHistoryBucketing.buckets(
                    from: monitor.historySamples(kind: .keyboard, from: from, to: now),
                    size: range.bucketSize,
                    calendar: calendar
                ),
                color: .orange,
                range: range,
                domainStart: domainStart,
                domainEnd: now,
                calendar: calendar
            )
        }
        .padding(16)
        .frame(minWidth: 560, idealWidth: 640, minHeight: 500, idealHeight: 560)
    }
}

private struct DeviceHistoryChart: View {
    let title: String
    let buckets: [BatteryHistoryBucket]
    let color: Color
    let range: HistoryRange
    let domainStart: Date
    let domainEnd: Date
    let calendar: Calendar

    @State private var hovered: BatteryHistoryBucket?

    private var ticks: [Date] {
        BatteryHistoryBucketing.bucketStarts(
            from: domainStart,
            to: domainEnd,
            size: range.bucketSize,
            calendar: calendar
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.headline)
            if buckets.isEmpty {
                Text("暂无记录")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 150, alignment: .center)
            } else {
                Chart {
                    ForEach(buckets) { bucket in
                        LineMark(
                            x: .value("时间", bucket.start),
                            y: .value("电量", bucket.percent)
                        )
                        .foregroundStyle(color)
                        .interpolationMethod(.linear)
                        AreaMark(
                            x: .value("时间", bucket.start),
                            y: .value("电量", bucket.percent)
                        )
                        .foregroundStyle(color.opacity(0.14))
                        .interpolationMethod(.linear)
                        PointMark(
                            x: .value("时间", bucket.start),
                            y: .value("电量", bucket.percent)
                        )
                        .foregroundStyle(color)
                        .symbolSize(bucket.start == hovered?.start ? 70 : 36)
                    }

                    if let hovered {
                        RuleMark(x: .value("时间", hovered.start))
                            .foregroundStyle(color.opacity(0.45))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        PointMark(
                            x: .value("时间", hovered.start),
                            y: .value("电量", hovered.percent)
                        )
                        .foregroundStyle(color)
                        .symbolSize(80)
                        .annotation(position: hovered.percent > 82 ? .bottom : .top, spacing: 8) {
                            hoverLabel(hovered)
                        }
                    }
                }
                .chartYScale(domain: 0...100)
                .chartXScale(domain: domainStart...domainEnd)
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
                .chartXAxis {
                    AxisMarks(values: ticks) { value in
                        AxisGridLine()
                        AxisTick()
                        AxisValueLabel(collisionResolution: .greedy) {
                            if let date = value.as(Date.self) {
                                Text(tickLabel(date))
                                    .font(.caption2)
                            }
                        }
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        Rectangle()
                            .fill(Color.clear)
                            .contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let location):
                                    hovered = bucket(at: location, proxy: proxy, geometry: geometry)
                                case .ended:
                                    hovered = nil
                                }
                            }
                    }
                }
                .frame(minHeight: 160)
            }
        }
    }

    @ViewBuilder
    private func hoverLabel(_ bucket: BatteryHistoryBucket) -> some View {
        VStack(spacing: 1) {
            Text("\(bucket.percent)%")
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)
            Text(hoverTimeLabel(bucket.recordedAt))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(color.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
    }

    private func bucket(at location: CGPoint, proxy: ChartProxy, geometry: GeometryProxy) -> BatteryHistoryBucket? {
        guard let anchor = proxy.plotFrame else { return nil }
        let frame = geometry[anchor]
        let x = location.x - frame.origin.x
        guard x >= 0, x <= frame.width,
              location.y >= frame.minY, location.y <= frame.maxY,
              let date: Date = proxy.value(atX: x) else {
            return nil
        }
        let start = BatteryHistoryBucketing.startOfBucket(date, size: range.bucketSize, calendar: calendar)
        return buckets.first { $0.start == start }
    }

    private func tickLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        switch range {
        case .hours24:
            formatter.dateFormat = "H:mm"
        case .days7:
            formatter.dateFormat = "M/d H:mm"
        case .days30:
            formatter.dateFormat = "M/d"
        }
        return formatter.string(from: date)
    }

    private func hoverTimeLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        switch range {
        case .hours24:
            formatter.dateFormat = "H:mm"
        case .days7, .days30:
            formatter.dateFormat = "M/d H:mm"
        }
        return formatter.string(from: date)
    }
}
