import Foundation

/// Reads Logitech (Bolt) battery exclusively through the OpenLogi CLI.
///
/// IMPORTANT (per handoff doc): do NOT open a second HID++ session against the
/// Bolt receiver — that conflicts with the OpenLogi Agent. We only invoke
/// `openlogi` as a subprocess.
public struct LogitechBatteryService: Sendable {
    public static let openlogiPath = "/Applications/OpenLogi.app/Contents/MacOS/openlogi"
    public static let subprocessTimeout: TimeInterval = 5
    public static let cleanupGrace: TimeInterval = 1

    public var executablePath: String
    public var runner: any ProcessRunning
    public var fileExists: @Sendable (String) -> Bool
    public var confirmedIdentity: String?

    public init(
        executablePath: String = LogitechBatteryService.openlogiPath,
        runner: any ProcessRunning = POSIXProcessRunner(),
        fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        confirmedIdentity: String? = nil
    ) {
        self.executablePath = executablePath
        self.runner = runner
        self.fileExists = fileExists
        self.confirmedIdentity = confirmedIdentity
    }

    public static func isCharging(from status: String?) -> Bool {
        LogitechParsing.isCharging(from: status)
    }

    public static func parseList(_ output: String) -> [LogitechDevice] {
        LogitechParsing.parseList(output)
    }

    /// One read, preferring the structured `api devices` output and falling back
    /// to the human-readable `list` text on older OpenLogi builds.
    public func read() -> LogitechReadOutcome {
        guard fileExists(executablePath) else {
            return .failed("未安装 OpenLogi")
        }

        switch readAPIDevices() {
        case .devices(let devices, let inventory):
            if let device = LogitechParsing.selectMouse(from: devices, confirmedIdentity: confirmedIdentity) {
                return .device(device)
            }
            if let inventory, inventory != "ready" {
                return .failed("OpenLogi 清单未就绪（\(inventory)）")
            }
            let online = devices.filter(\.online)
            if online.contains(where: { LogitechParsing.classify(kind: $0.kind) == .mouse && !LogitechParsing.isValidPercent($0.percent) }) {
                return .invalid("鼠标电量超出有效范围")
            }
            if online.contains(where: { LogitechParsing.classify(kind: $0.kind) == .mouse }) == false,
               online.contains(where: { LogitechParsing.classify(kind: $0.kind) == .missing }) {
                return .noDevices
            }
            return .noDevices
        case .unsupported(let jsonReason):
            return readList(previousFailure: jsonReason)
        case .failed(let jsonReason):
            return readList(previousFailure: jsonReason)
        }
    }

    private enum APIResult {
        case devices([LogitechDevice], inventory: String?)
        case unsupported(String)
        case failed(String)
    }

    private func readAPIDevices() -> APIResult {
        guard let result = runner.run(
            [executablePath, "api", "devices"],
            timeout: Self.subprocessTimeout,
            cleanupGrace: Self.cleanupGrace
        ) else {
            return .failed("openlogi 无响应")
        }
        if result.timedOut {
            return .failed("openlogi 超时（\(Int(Self.subprocessTimeout)) 秒）")
        }
        if result.exitCode != 0 {
            return .unsupported("openlogi api 退出码 \(result.exitCode)")
        }

        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let reason = LogitechParsing.jsonFailureReason(text) {
            return .failed(reason)
        }
        if let parsed = LogitechParsing.parseJSON(text) {
            return .devices(parsed.devices, inventory: parsed.inventory)
        }
        return .unsupported("openlogi api 返回无法解析")
    }

    private func readList(previousFailure: String) -> LogitechReadOutcome {
        guard let result = runner.run(
            [executablePath, "list"],
            timeout: Self.subprocessTimeout,
            cleanupGrace: Self.cleanupGrace
        ) else {
            return .failed("\(previousFailure)；openlogi list 无响应")
        }
        if result.timedOut {
            return .failed("\(previousFailure)；openlogi list 超时（\(Int(Self.subprocessTimeout)) 秒）")
        }
        if result.exitCode != 0 {
            let tail = result.text
                .split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .last(where: { !$0.isEmpty })
            return .failed("\(previousFailure)；\(tail ?? "openlogi 退出码 \(result.exitCode)")")
        }

        let devices = LogitechParsing.parseList(result.text)
        if let mouse = LogitechParsing.selectMouse(from: devices, confirmedIdentity: confirmedIdentity) {
            return .device(mouse)
        }
        if devices.contains(where: { LogitechParsing.classify(kind: $0.kind) == .mouse }) {
            return .invalid("鼠标读数无效")
        }
        return .noDevices
    }
}
