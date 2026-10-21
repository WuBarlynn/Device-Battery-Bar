import Foundation

/// A single Logitech device parsed from `openlogi list` output.
struct LogitechDevice {
    let name: String
    let wpid: String
    let percent: Int
    let status: String?
    let isCharging: Bool
}

/// Reads Logitech (Bolt) battery exclusively through the OpenLogi CLI.
///
/// IMPORTANT (per handoff doc): do NOT open a second HID++ session against the
/// Bolt receiver — that conflicts with the OpenLogi Agent. We only invoke
/// `openlogi` as a subprocess.
enum LogitechBatteryService {
    static let openlogiPath = "/Applications/OpenLogi.app/Contents/MacOS/openlogi"

    /// OpenLogi reports "charging" vs "discharging" in the status text. A naive
    /// `contains("charging")` would also match "discharging", so exclude it first.
    static func isCharging(from status: String?) -> Bool {
        guard let lower = status?.lowercased() else { return false }
        if lower.contains("discharging") { return false }
        return lower.contains("charging")
    }

    /// Recommended order: `api devices` (JSON, if available) → parse `list`.
    static func read() -> DeviceState {
        if let device = readAPIDevices() {
            return device
        }
        guard let output = run([openlogiPath, "list"]) else {
            return .absent(kind: .mouse, name: "罗技鼠标（需 OpenLogi Agent）")
        }
        guard let first = parseList(output).first else {
            return .absent(kind: .mouse, name: "罗技鼠标（需 OpenLogi Agent）")
        }
        return DeviceState(
            kind: .mouse,
            name: first.name,
            percent: first.percent,
            isCharging: first.isCharging,
            isPresent: true,
            connectionLabel: "OpenLogi / Logi Bolt",
            statusText: first.status,
            warning: nil
        )
    }

    // MARK: - `openlogi api devices` (future versions; currently 0.8.x has none)

    static func readAPIDevices() -> DeviceState? {
        guard FileManager.default.fileExists(atPath: openlogiPath) else { return nil }
        guard let out = run([openlogiPath, "api", "devices"]), !out.isEmpty else { return nil }

        // Heuristic: bail on obvious "error: ..." text before JSON parsing.
        let firstLine = out.split(separator: "\n").first.map(String.init) ?? ""
        let looksLikeJSON = out.hasPrefix("[") || out.hasPrefix("{")
        if firstLine.lowercased().hasPrefix("error") && !looksLikeJSON {
            return nil
        }

        guard let data = out.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) else { return nil }

        var items: [[String: Any]] = []
        if let list = obj as? [[String: Any]] {
            items = list
        } else if let dict = obj as? [String: Any] {
            if let d = dict["devices"] as? [[String: Any]] { items = d }
            else if let d = dict["items"] as? [[String: Any]] { items = d }
        }

        for item in items {
            guard let battery = item["battery"] as? [String: Any],
                  let pct = battery["percentage"] as? Int else { continue }
            let name = (item["name"] as? String) ?? (item["product"] as? String) ?? "Logitech"
            let status = (battery["status"] as? String) ?? (battery["level"] as? String)
            return DeviceState(
                kind: .mouse,
                name: name,
                percent: pct,
                isCharging: isCharging(from: status),
                isPresent: true,
                connectionLabel: "OpenLogi / Logi Bolt",
                statusText: status,
                warning: nil
            )
        }
        return nil
    }

    // MARK: - `openlogi list` text parsing

    /// Sample line:
    ///   `slot 1 ○ MX Anywhere 3 (mouse, wpid=b037, battery=40% good (charging))`
    /// (the leading `slot N symbol` may be absent on some versions)
    static func parseList(_ output: String) -> [LogitechDevice] {
        var devices: [LogitechDevice] = []
        var seenWpid = Set<String>()

        for raw in output.split(separator: "\n") {
            let s = String(raw).trimmingCharacters(in: .whitespaces)
            guard let bm = s.firstMatch(of: #/battery=(\d+)%/#),
                  let percent = Int(bm.output.1) else { continue }

            var wpid = ""
            if let wm = s.firstMatch(of: #/wpid=([0-9a-fA-F]+)/#) {
                wpid = String(wm.output.1).lowercased()
            }

            // Name: "… slot N <symbol> <Name> (kind, wpid=…)". The slot marker is
            // preceded by status circles (●/○), so don't anchor at the line start.
            var name: String
            if let nm = s.firstMatch(of: #/slot\s+\d+\s+\S+\s+(.+?)\s*\(/#) {
                name = String(nm.output.1).trimmingCharacters(in: .whitespaces)
            } else {
                name = s.components(separatedBy: " (").first ?? "Logitech"
                name = name.trimmingCharacters(in: .whitespaces)
            }

            // Status: text after "battery=NN%".
            var status: String?
            if let afterIdx = s.range(of: "battery=") {
                let tail = String(s[afterIdx.upperBound...])
                if let pctIdx = tail.range(of: "%") {
                    let st = String(tail[pctIdx.upperBound...])
                        .trimmingCharacters(in: .whitespaces)
                        .trimmingCharacters(in: CharacterSet(charactersIn: ")"))
                    if !st.isEmpty { status = st }
                }
            }

            // De-duplicate by wpid (same receiver can report duplicate slots).
            if !wpid.isEmpty {
                if seenWpid.contains(wpid) { continue }
                seenWpid.insert(wpid)
            }

            devices.append(LogitechDevice(
                name: name,
                wpid: wpid,
                percent: percent,
                status: status,
                isCharging: isCharging(from: status)
            ))
        }
        return devices
    }

    // MARK: - Subprocess helper

    static func run(_ args: [String], timeout: TimeInterval = 8) -> String? {
        guard FileManager.default.fileExists(atPath: args[0]) else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: args[0])
        proc.arguments = Array(args.dropFirst())
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do { try proc.run() } catch { return nil }

        let sem = DispatchSemaphore(value: 0)
        var result: String?
        DispatchQueue.global(qos: .utility).async {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            result = String(data: data, encoding: .utf8)
            sem.signal()
        }
        if sem.wait(timeout: .now() + timeout) == .timedOut {
            proc.terminate()
            return nil
        }
        return result
    }
}
