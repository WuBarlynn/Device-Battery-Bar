import SwiftUI
import AppKit
import UniformTypeIdentifiers
import BatteryHistory
import DeviceBatteryCore

private struct HistoryPosition: Equatable {
    var end: Date?
}

struct BatteryHistoryView: View {
    @EnvironmentObject private var monitor: BatteryMonitor
    @State private var range: BatteryHistoryRange = .hours24
    @State private var kind: DeviceKind = .mouse
    @State private var historicalEnd: Date?
    @State private var newerPositions: [HistoryPosition] = []
    @State private var month: Date?
    @State private var report = BatteryHistoryReport()
    @State private var period: BatteryHistoryPeriod?
    @State private var size: BatteryHistoryBucketSize = .hour
    @State private var overview = HistoryOverview(earliest: nil, count: 0)
    @State private var latest: BatteryHistorySample?
    @State private var errorMessage: String?
    @State private var backupMessage: String?
    @State private var hovered: Date?
    @State private var detailPage = 0
    @State private var showAllCharges = false
    @State private var loadGeneration = 0
    @State private var cachedClosedReport: (kind: DeviceKind, period: BatteryHistoryPeriod, report: BatteryHistoryReport)?

    private let calendar = Calendar.current

    private struct LoadKey: Equatable {
        var range: BatteryHistoryRange
        var kind: DeviceKind
        var historicalEnd: Date?
        var month: Date?
        var revision: Int
    }

    private var loadKey: LoadKey {
        LoadKey(range: range, kind: kind, historicalEnd: historicalEnd,
                month: month, revision: monitor.historyRevision)
    }

    private var color: Color { kind == .mouse ? .blue : .orange }
    private var isCurrent: Bool { period?.endInclusive ?? true }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let historyError = monitor.historyError {
                        Label(historyError, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else if monitor.historyRecovered {
                        Label("电量历史已恢复写入", systemImage: "checkmark.circle")
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 14)
                    }
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else if report.buckets.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "chart.xyaxis.line")
                                .font(.system(size: 32))
                                .foregroundStyle(.secondary)
                            Text("所选时段暂无记录")
                                .font(.headline)
                            Text("切换时间范围或设备，或切换到其他时段查看。")
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 340)
                    } else if let period {
                        summaryCards
                        BatteryHistoryCharts(
                            report: report,
                            data: HistoryChartData(period: period, size: size, calendar: calendar),
                            color: color,
                            hovered: $hovered
                        )
                        detailTables
                        footer
                    }
                }
                .padding(20)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 780, idealWidth: 1000, minHeight: 600, idealHeight: 820)
        .onAppear { reload() }
.onChange(of: loadKey) { old, new in
            reload()
            if old.range != new.range || old.kind != new.kind ||
                old.historicalEnd != new.historicalEnd || old.month != new.month {
                detailPage = 0
                showAllCharges = false
                hovered = nil
            }
        }
        .alert("备份电量历史", isPresented: Binding(
            get: { backupMessage != nil },
            set: { if !$0 { backupMessage = nil } }
        )) {
            Button("好", role: .cancel) { backupMessage = nil }
        } message: {
            Text(backupMessage ?? "")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("电量历史")
                        .font(.title2.bold())
                    Text(storageDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("设备", selection: $kind) {
                    Text("鼠标 · Logitech").tag(DeviceKind.mouse)
                    Text("键盘 · NuPhy").tag(DeviceKind.keyboard)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 300)

                Menu {
                    Button("备份全部数据…") { backup() }
                    Button("在 Finder 中显示数据库") {
                        NSWorkspace.shared.activateFileViewerSelecting([BatteryHistoryStore.defaultDatabaseURL()])
                    }
                } label: {
                    Label("数据", systemImage: "externaldrive")
                }
                .fixedSize()
            }

            HStack(spacing: 12) {
                Picker("范围", selection: Binding<BatteryHistoryRange?>(
                    get: { month == nil ? range : nil },
                    set: { selection in
                        guard let newRange = selection else { return }
                        let anchor = historicalEnd ?? (month == nil ? nil : period?.end)
                        range = newRange
                        month = nil
                        newerPositions = []
                        if newRange == .all {
                            historicalEnd = nil
                        } else if let anchor, anchor < Date() {
                            historicalEnd = anchor
                        }
                    }
                )) {
                    ForEach(BatteryHistoryRange.allCases) { item in
                        Text(item.rawValue).tag(Optional(item))
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                monthMenu
            }

            HStack(spacing: 10) {
                Button { goPrevious() } label: {
                    Label("上一时段", systemImage: "chevron.left")
                }
                .disabled(!canGoPrevious)

                Text(periodDescription)
                    .font(.callout.monospacedDigit())
                    .fontWeight(.medium)
                    .frame(minWidth: 250)
                    .textSelection(.enabled)

                Button { goNext() } label: {
                    HStack(spacing: 4) {
                        Text("下一时段")
                        Image(systemName: "chevron.right")
                    }
                }
                .disabled(!canGoNext)

                if historicalEnd != nil || month != nil {
                    Button("回到当前") {
                        historicalEnd = nil
                        newerPositions = []
                        month = nil
                                }
                }
                Spacer()
                Text(deviceName)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .controlSize(.regular)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(.bar)
    }

    private var monthMenu: some View {
        Menu {
            ForEach(availableMonths, id: \.self) { date in
                Button(HistoryFormat.date(date, "yyyy年M月")) {
                    month = date
                    historicalEnd = nil
                    newerPositions = []
                }
            }
        } label: {
            Label(month.map { HistoryFormat.date($0, "yyyy年M月") } ?? "按月查看", systemImage: "calendar")
        }
        .fixedSize()
        .disabled(availableMonths.isEmpty)
    }

    private var availableMonths: [Date] {
        guard let earliest = overview.earliest else { return [] }
        let now = Date()
        var current = BatteryHistoryBucketing.startOfBucket(now, size: .month, calendar: calendar)
        let first = BatteryHistoryBucketing.startOfBucket(earliest, size: .month, calendar: calendar)
        var result: [Date] = []
        while current >= first && result.count < 1200 {
            result.append(current)
            guard let prev = calendar.date(byAdding: .month, value: -1, to: current), prev < current else { break }
            current = prev
        }
        return result
    }

    private var canGoPrevious: Bool {
        guard month != nil || range != .all,
              let period, let earliest = overview.earliest else { return false }
        return earliest < period.start
    }

    private var canGoNext: Bool {
        if month != nil { return !isCurrent }
        return range != .all && historicalEnd != nil
    }

    private func goPrevious() {
        guard canGoPrevious, let period else { return }
        if let month {
            self.month = calendar.date(byAdding: .month, value: -1, to: month)
        } else {
            newerPositions.append(HistoryPosition(end: historicalEnd))
            historicalEnd = period.start
        }
    }

    private func goNext() {
        guard canGoNext else { return }
        if let month {
            self.month = calendar.date(byAdding: .month, value: 1, to: month)
        } else if let next = newerPositions.popLast() {
            historicalEnd = next.end
        } else if let historicalEnd {
            let end = range.shifted(historicalEnd, by: 1, calendar: calendar)
            self.historicalEnd = end >= Date() ? nil : end
        }
    }

    private var storageDescription: String {
        guard let earliest = overview.earliest else { return "所有电量记录永久保存在本机" }
        return "全部数据永久保存在本机 · 自 \(HistoryFormat.date(earliest, "yyyy-MM-dd")) 起 · 共 \(overview.count) 条记录"
    }

    private var periodDescription: String {
        guard let period else { return "" }
        let format = range == .hours24 && month == nil ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd"
        return "\(HistoryFormat.date(period.start, format))  —  \(HistoryFormat.date(period.end, format))"
    }

    private var deviceName: String {
        report.last?.deviceName ?? (kind == .mouse ? monitor.snapshot.mouse.name : monitor.snapshot.keyboard.name)
    }

    private var summaryCards: some View {
        let displayed = isCurrent ? (latest ?? report.last) : report.last
        let rate = report.averagePerDay
        let liveState = kind == .mouse ? monitor.snapshot.mouse : monitor.snapshot.keyboard
        let liveCharging = isCurrent && HistoryPresentation.showsLiveCharging(
            lastSampleAt: displayed?.recordedAt,
            lastSampleCharging: displayed?.isCharging ?? false,
            inferredOngoing: report.charges.last?.isOngoing == true,
            deviceCurrentlyCharging: liveState.isCharging,
            devicePresent: liveState.isPresent,
            now: Date()
        )
        let remaining: String = {
            guard let displayed else { return "—" }
            return HistoryPresentation.remainingLabel(
                report: report,
                percent: displayed.percent,
                liveCharging: liveCharging
            )
        }()
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            SummaryCard(
                title: isCurrent ? "最新电量" : "期末电量",
                value: displayed.map { "\($0.percent)%" } ?? "—",
                detail: displayed.map { HistoryFormat.date($0.recordedAt, "M月d日 HH:mm") } ?? "",
                icon: "battery.75percent", color: color
            )
            SummaryCard(
                title: "累计耗电",
                value: "\(report.consumed)%",
                detail: "充电累计增加 \(report.gained)%",
                icon: "bolt", color: color
            )
            SummaryCard(
                title: "平均每日耗电",
                value: rate.map { HistoryFormat.number($0) + "%" } ?? "数据不足",
                detail: report.averagePerHour.map { "每小时约 " + HistoryFormat.number($0) + "%" } ?? "",
                icon: "chart.line.downtrend.xyaxis", color: color
            )
            SummaryCard(
                title: isCurrent ? "预计剩余时间" : "期末预计剩余",
                value: remaining,
                detail: "按所选时段的平均耗电估算",
                icon: "clock", color: color
            )
            SummaryCard(
                title: "满电预计可用",
                value: report.daysPerFullCharge.map(HistoryFormat.days) ?? "数据不足",
                detail: "按 100% 电量折算",
                icon: "calendar", color: color
            )
            SummaryCard(
                title: "充电次数",
                value: "\(report.charges.count) 次",
                detail: report.charges.last.map { "最近一次 \($0.fromPercent)% → \($0.toPercent)%" } ?? "所选时段未发现充电",
                icon: "bolt.fill", color: .green
            )
            SummaryCard(
                title: "电量区间",
                value: "\(report.minimum ?? 0)% – \(report.maximum ?? 0)%",
                detail: "开始 \(report.first?.percent ?? 0)% · 结束 \(report.last?.percent ?? 0)%",
                icon: "arrow.up.arrow.down", color: color
            )
            SummaryCard(
                title: "记录数量",
                value: "\(report.sampleCount)",
                detail: "\(report.buckets.count) 个时段有数据 · \(size.label)",
                icon: "list.number", color: color
            )
        }
    }

    private var detailTables: some View {
        VStack(alignment: .leading, spacing: 16) {
            HistoryPanel {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("充电记录", systemImage: "bolt.fill")
                            .font(.headline)
                        Spacer()
                        Text("\(report.charges.count) 次")
                            .foregroundStyle(.secondary)
                    }
                    if report.charges.isEmpty {
                        Text("所选时段未发现充电记录")
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        let charges = Array(report.charges.reversed())
                        let visible = showAllCharges ? charges : Array(charges.prefix(6))
                        ForEach(visible) { event in
                            HStack(spacing: 12) {
                                Image(systemName: "battery.100percent.bolt")
                                    .foregroundStyle(.green)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(HistoryFormat.date(event.start, "yyyy-MM-dd HH:mm"))  —  \(HistoryFormat.date(event.end, "yyyy-MM-dd HH:mm"))")
                                        .monospacedDigit()
                                    HStack(spacing: 8) {
                                        Text(event.isInferred ? "根据电量上升识别" : "设备报告充电")
                                        if event.crossesGap { Text("期间有记录中断，时间为推断") }
                                        if event.isOngoing && liveChargingForEvents {
                                            Text("仍在充电").foregroundStyle(.green)
                                        } else if event.isOngoing {
                                            Text("历史充电事件")
                                        }
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(event.fromPercent)% → \(event.toPercent)%")
                                    .fontWeight(.semibold)
                                    .monospacedDigit()
                                Text("+\(event.gained)%")
                                    .foregroundStyle(.green)
                                    .monospacedDigit()
                                    .frame(width: 55, alignment: .trailing)
                            }
                            if event.id != visible.last?.id { Divider() }
                        }
                        if charges.count > 6 {
                            Button(showAllCharges ? "收起" : "显示全部 \(charges.count) 次充电") {
                                showAllCharges.toggle()
                            }
                            .buttonStyle(.link)
                        }
                    }
                }
            }

            HistoryPanel {
                VStack(alignment: .leading, spacing: 10) {
                    let rows = Array(report.buckets.reversed())
                    let pageSize = 12
                    let pages = max(1, (rows.count + pageSize - 1) / pageSize)
                    let page = min(detailPage, pages - 1)
                    let visible = Array(rows.dropFirst(page * pageSize).prefix(pageSize))

                    HStack {
                        Label("分时段耗电明细", systemImage: "tablecells")
                            .font(.headline)
                        Spacer()
                        Button { detailPage = max(0, page - 1) } label: {
                            Image(systemName: "chevron.left")
                        }
                        .disabled(page == 0)
                        Text("\(page + 1) / \(pages)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Button { detailPage = min(pages - 1, page + 1) } label: {
                            Image(systemName: "chevron.right")
                        }
                        .disabled(page >= pages - 1)
                    }

                    HStack {
                        Text("时段").frame(maxWidth: .infinity, alignment: .leading)
                        Text("末次读数").frame(width: 120, alignment: .leading)
                        Text("电量").frame(width: 70, alignment: .trailing)
                        Text("最低 – 最高").frame(width: 120, alignment: .trailing)
                        Text("耗电").frame(width: 80, alignment: .trailing)
                        Text("记录数").frame(width: 80, alignment: .trailing)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Divider()
                    ForEach(visible) { bucket in
                        let end = BatteryHistoryBucketing.endOfBucket(bucket.start, size: size)
                        HStack {
                            HStack(spacing: 6) {
                                Text("\(HistoryFormat.date(bucket.start, "yyyy-MM-dd HH:mm")) – \(HistoryFormat.date(end, size == .hour || size == .sixHours ? "MM-dd HH:mm" : "MM-dd"))")
                                if let charge = report.charging[bucket.start] {
                                    Label(charge.label, systemImage: "bolt.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.green)
                                        .fixedSize()
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Text(HistoryFormat.date(bucket.recordedAt, "MM-dd HH:mm"))
                                .frame(width: 120, alignment: .leading)
                            Text("\(bucket.percent)%")
                                .frame(width: 70, alignment: .trailing)
                            Text("\(bucket.minimum)% – \(bucket.maximum)%")
                                .frame(width: 120, alignment: .trailing)
                            Text("\(bucket.consumed)%")
                                .fontWeight(.semibold)
                                .frame(width: 80, alignment: .trailing)
                            Text("\(bucket.sampleCount)")
                                .frame(width: 80, alignment: .trailing)
                        }
                        .font(.callout.monospacedDigit())
                        .padding(.vertical, 3)
                        .background(hovered == bucket.start ? color.opacity(0.10) : Color.clear)
                    }
                }
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("曲线取每个时段的最后一次读数；耗电量根据原始读数累加下降值，不计充电上升。未充电状态下的小幅回升视为读数波动。")
            Text("空白时段表示没有记录，不会补成 0%。记录中断期间的耗电计入恢复记录时所在的时段。")
            if report.consumedAcrossGaps > 0 {
                Text("本时段有 \(report.consumedAcrossGaps)% 的耗电发生在超过 2 小时的记录中断期间。")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var liveChargingForEvents: Bool {
        let displayed = latest ?? report.last
        let liveState = kind == .mouse ? monitor.snapshot.mouse : monitor.snapshot.keyboard
        return isCurrent && HistoryPresentation.showsLiveCharging(
            lastSampleAt: displayed?.recordedAt,
            lastSampleCharging: displayed?.isCharging ?? false,
            inferredOngoing: report.charges.last?.isOngoing == true,
            deviceCurrentlyCharging: liveState.isCharging,
            devicePresent: liveState.isPresent,
            now: Date()
        )
    }

    private func reload() {
        loadGeneration += 1
        let generation = loadGeneration
        let requestedKind = kind
        Task {
            do {
                let now = Date()
                let info = try await monitor.historyOverview()
                let selected: BatteryHistoryPeriod
                let bucketSize: BatteryHistoryBucketSize
                if let month {
                    selected = .month(month, now: now, calendar: calendar)
                    bucketSize = .day
                } else {
                    selected = .make(range: range, historicalEnd: historicalEnd, now: now,
                                     earliest: info.earliest, calendar: calendar)
                    bucketSize = range.bucketSize(from: selected.start, to: selected.end)
                }

                let newReport: BatteryHistoryReport
                if !selected.endInclusive,
                   let cached = cachedClosedReport,
                   cached.kind == requestedKind,
                   cached.period == selected {
                    newReport = cached.report
                } else {
                    newReport = try await monitor.historyReport(kind: requestedKind, period: selected, size: bucketSize)
                }
                let newLatest = try await monitor.latestHistory(kind: requestedKind)
                guard generation == loadGeneration else { return }
                overview = info
                period = selected
                size = bucketSize
                report = newReport
                latest = newLatest
                errorMessage = nil
                if !selected.endInclusive {
                    cachedClosedReport = (requestedKind, selected, newReport)
                }
                if let hovered, !newReport.buckets.contains(where: { $0.start == hovered }) {
                    self.hovered = nil
                }
            } catch {
                guard generation == loadGeneration else { return }
                errorMessage = "无法读取电量历史：\(error)"
            }
        }
    }

    private func backup() {
        let panel = NSSavePanel()
        panel.title = "备份全部电量历史"
        panel.nameFieldStringValue = "battery-history-backup-\(HistoryFormat.date(Date(), "yyyy-MM-dd-HHmm")).sqlite"
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [UTType(filenameExtension: "sqlite") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await monitor.backupHistory(to: url)
                backupMessage = "已备份全部电量历史到：\n\(url.path)"
            } catch {
                backupMessage = "备份失败：\(error)"
            }
        }
    }
}

private struct SummaryCard: View {
    let title: String
    let value: String
    let detail: String
    let icon: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(title, systemImage: icon)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 23, weight: .semibold, design: .rounded))
                .foregroundStyle(color)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(13)
        .frame(maxWidth: .infinity, minHeight: 94, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.07)))
    }
}

struct HistoryPanel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.07)))
    }
}

enum HistoryFormat {
    private static var formatters: [String: DateFormatter] = [:]

    static func date(_ date: Date, _ format: String) -> String {
        let key = format + "|" + TimeZone.current.identifier
        if let formatter = formatters[key] { return formatter.string(from: date) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar.current
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = format
        formatters[key] = formatter
        return formatter.string(from: date)
    }

    static func number(_ value: Double) -> String {
        if value == 0 { return "0" }
        if value < 0.01 { return "<0.01" }
        return String(format: value < 10 ? "%.2f" : "%.1f", value)
    }

    static func days(_ value: Double) -> String {
        if value < 1 {
            return String(format: "%.1f 小时", value * 24)
        }
        return String(format: value < 10 ? "%.1f 天" : "%.0f 天", value)
    }
}
