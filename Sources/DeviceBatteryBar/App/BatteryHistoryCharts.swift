import SwiftUI
import Charts
import BatteryHistory
import DeviceBatteryCore

struct HistoryChartData {
    let size: BatteryHistoryBucketSize
    let calendar: Calendar
    let domainStart: Date
    let domainEnd: Date
    let ticks: [Date]

    init(period: BatteryHistoryPeriod, size: BatteryHistoryBucketSize, calendar: Calendar) {
        self.size = size
        self.calendar = calendar
        let start = BatteryHistoryBucketing.startOfBucket(period.start, size: size, calendar: calendar)
        let instant = period.endInclusive ? period.end : period.end.addingTimeInterval(-0.001)
        let last = BatteryHistoryBucketing.startOfBucket(max(instant, period.start), size: size, calendar: calendar)
        domainStart = start
        domainEnd = max(
            BatteryHistoryBucketing.endOfBucket(last, size: size, calendar: calendar),
            start.addingTimeInterval(1)
        )

        let starts = BatteryHistoryBucketing.bucketStarts(from: start, to: last, size: size, calendar: calendar)
        var candidates = starts
        switch size {
        case .hour:
            candidates = starts.filter { calendar.component(.hour, from: $0) % 3 == 0 }
        case .sixHours:
            candidates = starts.filter { calendar.component(.hour, from: $0) == 0 }
        case .day:
            if starts.count > 40 {
                candidates = starts.filter { [1, 15].contains(calendar.component(.day, from: $0)) }
            }
        case .twoDays, .week:
            if starts.count > 12 {
                let months = BatteryHistoryBucketing.bucketStarts(from: start, to: last, size: .month, calendar: calendar)
                    .filter { $0 >= start }
                if !months.isEmpty { candidates = months }
            }
        case .month, .year:
            break
        }
        if candidates.isEmpty { candidates = starts }
        let step = max(1, Int(ceil(Double(candidates.count) / 9.0)))
        ticks = stride(from: 0, to: candidates.count, by: step).map { candidates[$0] }
    }

    func end(_ start: Date) -> Date {
        BatteryHistoryBucketing.endOfBucket(start, size: size, calendar: calendar)
    }

    func center(_ start: Date) -> Date {
        let finish = end(start)
        return start.addingTimeInterval(finish.timeIntervalSince(start) / 2)
    }

    func interval(_ start: Date) -> String {
        HistoryFormat.date(start, "yyyy-MM-dd HH:mm") + " – " + HistoryFormat.date(end(start), "MM-dd HH:mm")
    }

    func tickLabel(_ date: Date) -> String {
        switch size {
        case .hour: return HistoryFormat.date(date, "HH:mm")
        case .sixHours, .day: return HistoryFormat.date(date, "M/d")
        case .twoDays, .week:
            return HistoryFormat.date(date, domainEnd.timeIntervalSince(domainStart) > 300 * 86400 ? "yy/M" : "M/d")
        case .month: return HistoryFormat.date(date, "yyyy/M")
        case .year: return HistoryFormat.date(date, "yyyy")
        }
    }
}

struct BatteryHistoryCharts: View {
    let report: BatteryHistoryReport
    let data: HistoryChartData
    let color: Color
    @Binding var hovered: Date?

    private var selected: BatteryHistoryBucket? {
        guard let hovered else { return nil }
        return report.buckets.first { $0.start == hovered }
    }

    var body: some View {
        VStack(spacing: 16) {
            HistoryPanel {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("电量变化", systemImage: "chart.xyaxis.line")
                            .font(.headline)
                        Spacer()
                        Label("\(data.size.label)末次读数", systemImage: "circle.fill")
                            .font(.caption)
                            .foregroundStyle(color)
                        Label("充电", systemImage: "bolt.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                    levelChart
                        .frame(height: 270)
                }
            }
            HistoryPanel {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("\(data.size.label)耗电量", systemImage: "chart.bar.fill")
                            .font(.headline)
                        Spacer()
                        Label("充电时段", systemImage: "bolt.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                        Text("累计 \(report.consumed)%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    consumptionChart
                        .frame(height: 190)
                }
            }
        }
    }

    private struct ChartPoint: Identifiable {
        let id: String
        let date: Date
        let percent: Int
        let series: String
        let isCharging: Bool
    }

    private var chartPoints: [ChartPoint] {
        var points: [ChartPoint] = []
        var previousSeries: Int?
        for segment in report.chartSegments {
            let series = "level-\(segment.series)"
            if previousSeries != segment.series {
                points.append(ChartPoint(
                    id: "\(series)-\(segment.from.start.timeIntervalSince1970)",
                    date: data.center(segment.from.start),
                    percent: segment.from.percent,
                    series: series,
                    isCharging: segment.isCharging
                ))
            }
            points.append(ChartPoint(
                id: "\(series)-\(segment.to.start.timeIntervalSince1970)",
                date: data.center(segment.to.start),
                percent: segment.to.percent,
                series: series,
                isCharging: segment.isCharging
            ))
            previousSeries = segment.series
        }
        return points
    }

    private var levelChart: some View {
        let points = chartPoints
        return Chart {
            ForEach(report.buckets) { bucket in
                if report.charging[bucket.start] != nil {
                    RectangleMark(
                        xStart: .value("开始", bucket.start),
                        xEnd: .value("结束", data.end(bucket.start)),
                        yStart: .value("底部", 0),
                        yEnd: .value("顶部", 100)
                    )
                    .foregroundStyle(Color.green.opacity(0.10))
                }
            }
            ForEach(points) { point in
                AreaMark(
                    x: .value("时间", point.date),
                    y: .value("电量", point.percent),
                    series: .value("分段", point.series),
                    stacking: .unstacked
                )
                .foregroundStyle((point.isCharging ? Color.green : color).opacity(point.isCharging ? 0.22 : 0.12))
                .interpolationMethod(.linear)

                LineMark(
                    x: .value("时间", point.date),
                    y: .value("电量", point.percent),
                    series: .value("分段", point.series)
                )
                .foregroundStyle(point.isCharging ? Color.green : color)
                .lineStyle(StrokeStyle(lineWidth: point.isCharging ? 2.5 : 2))
                .interpolationMethod(.linear)

            }
            ForEach(report.buckets) { bucket in
                PointMark(
                    x: .value("时间", data.center(bucket.start)),
                    y: .value("电量", bucket.percent)
                )
                .foregroundStyle(report.charging[bucket.start] != nil ? Color.green : color)
                .symbolSize(hovered == bucket.start ? 80 : (report.charging[bucket.start] != nil ? 40 : (report.buckets.count > 60 ? 12 : 25)))
            }
            if let hovered {
                RuleMark(x: .value("选中", data.center(hovered)))
                    .foregroundStyle(Color.secondary.opacity(0.65))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        .chartYScale(domain: 0...100)
        .chartXScale(domain: data.domainStart...data.domainEnd)
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, 25, 50, 75, 100]) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let n = value.as(Int.self) {
                        Text("\(n)%").frame(width: 38, alignment: .trailing)
                    }
                }
            }
        }
        .chartXAxis { xAxis }
        .chartOverlay { proxy in overlay(proxy, consumption: false) }
    }

    private var consumptionChart: some View {
        let maximum = max(5, report.buckets.map(\.consumed).max() ?? 0)
        return Chart {
            ForEach(report.buckets) { bucket in
                if report.charging[bucket.start] != nil {
                    RectangleMark(
                        xStart: .value("开始", bucket.start),
                        xEnd: .value("结束", data.end(bucket.start)),
                        yStart: .value("底部", 0),
                        yEnd: .value("顶部", maximum)
                    )
                    .foregroundStyle(Color.green.opacity(0.12))
                    RuleMark(
                        xStart: .value("开始", bucket.start),
                        xEnd: .value("结束", data.end(bucket.start)),
                        y: .value("充电标记", Double(maximum) * 0.025)
                    )
                    .foregroundStyle(Color.green)
                    .lineStyle(StrokeStyle(lineWidth: 4))
                }
            }
            ForEach(report.buckets) { bucket in
                let end = data.end(bucket.start)
                let inset = end.timeIntervalSince(bucket.start) * 0.12
                let isCharging = report.charging[bucket.start] != nil
                RectangleMark(
                    xStart: .value("开始", bucket.start.addingTimeInterval(inset)),
                    xEnd: .value("结束", end.addingTimeInterval(-inset)),
                    yStart: .value("耗电", 0),
                    yEnd: .value("耗电", bucket.consumed)
                )
                .foregroundStyle((isCharging ? Color.green : color).opacity(hovered == nil || hovered == bucket.start ? 0.8 : 0.35))
                .cornerRadius(2)
            }
            if let hovered {
                RuleMark(x: .value("选中", data.center(hovered)))
                    .foregroundStyle(Color.secondary.opacity(0.65))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        .chartYScale(domain: 0...maximum)
        .chartXScale(domain: data.domainStart...data.domainEnd)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let n = value.as(Int.self) {
                        Text("\(n)%").frame(width: 38, alignment: .trailing)
                    } else if let n = value.as(Double.self) {
                        Text("\(HistoryFormat.number(n))%").frame(width: 38, alignment: .trailing)
                    }
                }
            }
        }
        .chartXAxis { xAxis }
        .chartOverlay { proxy in overlay(proxy, consumption: true) }
    }

    private var xAxis: some AxisContent {
        AxisMarks(values: data.ticks) { value in
            AxisGridLine()
            AxisTick()
            AxisValueLabel {
                if let date = value.as(Date.self) {
                    Text(data.tickLabel(date)).font(.caption2)
                }
            }
        }
    }

    private func overlay(_ proxy: ChartProxy, consumption: Bool) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard let anchor = proxy.plotFrame else { hovered = nil; return }
                            let frame = geometry[anchor]
                            guard frame.contains(location),
                                  let date: Date = proxy.value(atX: location.x - frame.minX) else {
                                hovered = nil
                                return
                            }
                            let clamped = min(max(date, data.domainStart), data.domainEnd.addingTimeInterval(-0.001))
                            hovered = BatteryHistoryBucketing.startOfBucket(clamped, size: data.size, calendar: data.calendar)
                        case .ended:
                            hovered = nil
                        }
                    }

                if let hovered, let anchor = proxy.plotFrame {
                    let frame = geometry[anchor]
                    let width: CGFloat = 238
                    let height: CGFloat = selected.map { report.charging[$0.start] != nil ? 148 : 126 } ?? 66
                    let x = frame.minX + (proxy.position(forX: data.center(hovered)) ?? 0)
                    let leftLimit = frame.minX
                    let rightLimit = max(leftLimit, frame.maxX - width)
                    let left = min(max(x + 12, leftLimit), rightLimit)
                    // Flip to the left of the pointer near the right edge.
                    let adjustedLeft = x + 12 + width > frame.maxX
                        ? min(max(x - width - 12, leftLimit), rightLimit) : left

                    VStack(alignment: .leading, spacing: 5) {
                        Text(data.interval(hovered))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if let bucket = selected {
                            HStack(alignment: .firstTextBaseline, spacing: 16) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("电量").font(.caption2).foregroundStyle(.secondary)
                                    Text("\(bucket.percent)%")
                                        .font(.system(size: 21, weight: .bold, design: .rounded))
                                        .foregroundStyle(report.charging[bucket.start] != nil ? Color.green : color)
                                }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("本时段耗电").font(.caption2).foregroundStyle(.secondary)
                                    Text("\(bucket.consumed)%")
                                        .font(.system(size: 21, weight: .bold, design: .rounded))
                                }
                            }
                            Text("采样时间：" + HistoryFormat.date(bucket.recordedAt, "yyyy-MM-dd HH:mm:ss"))
                                .font(.caption2)
                            if let charge = report.charging[bucket.start] {
                                Label(charge.label, systemImage: "bolt.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.green)
                            }
                            Text("最低 \(bucket.minimum)% · 最高 \(bucket.maximum)% · \(bucket.sampleCount) 次记录")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("此时段无记录")
                                .font(.callout.weight(.medium))
                        }
                    }
                    .padding(10)
                    .frame(width: width, alignment: .leading)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder((selected.flatMap { report.charging[$0.start] } != nil ? Color.green : color).opacity(0.4)))
                    .shadow(color: .black.opacity(0.16), radius: 5, y: 2)
                    .offset(x: adjustedLeft, y: tooltipTop(frame: frame, height: height, consumption: consumption))
                    .allowsHitTesting(false)
                }
            }
        }
    }

    private func tooltipTop(frame: CGRect, height: CGFloat, consumption: Bool) -> CGFloat {
        if !consumption, let selected, selected.percent >= 55 {
            return max(frame.minY, frame.maxY - height - 4)
        }
        return frame.minY + 4
    }
}
