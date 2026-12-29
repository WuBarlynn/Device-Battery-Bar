import Foundation
import BatteryHistory

public enum EstimateConfidence: String, Sendable, Equatable {
    case normal
    case low
    case insufficient
}

public enum HistoryPresentation {
    /// Continuity window used to decide whether a historical charging event is
    /// still happening now. Two normal poll cycles.
    public static let liveContinuity: TimeInterval = 120

    public static func isSorted(_ samples: [BatteryHistorySample]) -> Bool {
        guard samples.count > 1 else { return true }
        for i in 1..<samples.count {
            let prev = samples[i - 1]
            let cur = samples[i]
            if cur.recordedAt < prev.recordedAt { return false }
            if cur.recordedAt == prev.recordedAt && cur.id < prev.id { return false }
        }
        return true
    }

    /// Historical events stay in the report. The live "still charging" label
    /// requires a recent sample and a current charging indication.
    public static func showsLiveCharging(
        lastSampleAt: Date?,
        lastSampleCharging: Bool,
        inferredOngoing: Bool,
        deviceCurrentlyCharging: Bool,
        devicePresent: Bool,
        now: Date,
        continuity: TimeInterval = liveContinuity
    ) -> Bool {
        guard devicePresent, let lastSampleAt else { return false }
        guard now.timeIntervalSince(lastSampleAt) <= continuity else { return false }
        return lastSampleCharging || inferredOngoing || deviceCurrentlyCharging
    }

    public static func confidence(for report: BatteryHistoryReport) -> EstimateConfidence {
        if report.duration < 24 * 3600 || report.sampleCount < 2 {
            return .insufficient
        }
        if report.consumed > 0, Double(report.consumedAcrossGaps) / Double(report.consumed) > 0.5 {
            return .low
        }
        return .normal
    }

    public static func remainingLabel(
        report: BatteryHistoryReport,
        percent: Int,
        liveCharging: Bool
    ) -> String {
        if liveCharging { return "充电中" }
        switch confidence(for: report) {
        case .insufficient:
            return "数据不足"
        case .low:
            if let days = report.remainingDays(for: percent) {
                return String(format: days < 1 ? "%.1f 小时（低可信度）" : "%.1f 天（低可信度）", days < 1 ? days * 24 : days)
            }
            return "数据不足"
        case .normal:
            guard let days = report.remainingDays(for: percent) else { return "数据不足" }
            if days < 1 { return String(format: "%.1f 小时", days * 24) }
            return String(format: days < 10 ? "%.1f 天" : "%.0f 天", days)
        }
    }
}
