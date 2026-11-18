import Foundation

/// A single Logitech device parsed from OpenLogi output.
struct LogitechDevice {
    let name: String
    let wpid: String
    let kind: String?
    let percent: Int
    let status: String?
    let isCharging: Bool
}

/// Outcome of one mouse read.
///
/// `noDevices` and `failed` are deliberately different: a mouse that is simply
/// switched off must clear the menu bar, while a CLI that timed out should keep
/// the last good reading on screen instead of blanking the ring.
enum LogitechReadOutcome {
    case device(LogitechDevice)
    case noDevices
    case failed(String)
}

/// Reads Logitech (Bolt) battery exclusively through the OpenLogi CLI.
///
/// IMPORTANT (per handoff doc): do NOT open a second HID++ session against the
/// Bolt receiver — that conflicts with the OpenLogi Agent. We only invoke
/// `openlogi` as a subprocess.
enum LogitechBatteryService {
    static let openlogiPath = "/Applications/OpenLogi.app/Contents/MacOS/openlogi"

    /// openlogi normally answers in ~0.2 s; anything slower means the agent is
    /// wedged. Keep this short so one bad poll cannot stall the 60 s refresh loop.
    static let subprocessTimeout: TimeInterval = 5

    /// OpenLogi reports "charging" vs "discharging" in the status text. A naive
    /// `contains("charging")` would also match "discharging", so exclude it first.
    static func isCharging(from status: String?) -> Bool {
        guard let lower = status?.lowercased() else { return false }
        if lower.contains("discharging") { return false }
        return lower.contains("charging")
    }

    /// One read, preferring the structured `api devices` output and falling back
    /// to the human-readable `list` text on older OpenLogi builds.
    static func read() -> LogitechReadOutcome {
        guard FileManager.default.fileExists(atPath: openlogiPath) else {
            return .failed("未安装 OpenLogi")
        }

        switch readAPIDevices() {
        case .devices(let devices, let inventory):
            let online = devices.filter { $0.online != false }
            let ordered = online.filter { ($0.kind ?? "").lowercased() == "mouse" }
                + online.filter { ($0.kind ?? "").lowercased() != "mouse" }
            if let device = ordered.lazy.compactMap(toDevice).first {
                return .device(device)
            }
            // An inventory that is still starting up is not "no mouse": keep the
            // previous reading instead of clearing the ring.
            if let inventory, inventory != "ready" {
                return .failed("OpenLogi 清单未就绪（\(inventory)）")
            }
            // The API worked (inventory ready) and reports no usable mouse.
            return .noDevices
        case .unsupported, .failed:
            // Older CLI without a JSON API, or an agent hiccup: the text path is
            // still worth one bounded attempt.
            return readList()
        }
    }

    // MARK: - `openlogi api devices` (JSON, OpenLogi 0.8.17+)

    private struct APIBattery: Decodable {
        let percentage: Int?
        let level: String?
        let status: String?
    }

    private struct APIDevice: Decodable {
        let name: String?
        let product: String?
        let kind: String?
        let online: Bool?
        let battery: APIBattery?
    }

    private struct APIData: Decodable {
        let inventory: String?
        let devices: [APIDevice]?
    }

    /// Envelope: `{"schema_version":1,"ok":true,"data":{"inventory":"ready","devices":[...]}}`
    private struct APIEnvelope: Decodable {
        let ok: Bool?
        let data: APIData?
    }

    private enum APIResult {
        case devices([APIDevice], inventory: String?)
        case unsupported
        case failed(String)
    }

    private static func readAPIDevices() -> APIResult {
        guard let result = run([openlogiPath, "api", "devices"], timeout: subprocessTimeout) else {
            return .failed("openlogi 无响应")
        }
        if result.timedOut {
            return .failed("openlogi 超时（\(Int(subprocessTimeout)) 秒）")
        }
        if result.exitCode != 0 {
            // 0.8.x printed "error: unrecognised subcommand" here; fall back to `list`.
            return .unsupported
        }

        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = text.data(using: .utf8), !text.isEmpty else { return .unsupported }
        let decoder = JSONDecoder()

        if let envelope = try? decoder.decode(APIEnvelope.self, from: data) {
            if envelope.ok == false { return .failed("OpenLogi Agent 未就绪") }
            guard let payload = envelope.data, let devices = payload.devices else {
                return .unsupported
            }
            return .devices(devices, inventory: payload.inventory)
        }
        if let list = try? decoder.decode([APIDevice].self, from: data) {
            return .devices(list, inventory: nil)
        }
        return .unsupported
    }

    private static func toDevice(_ api: APIDevice) -> LogitechDevice? {
        guard let battery = api.battery,
              let percent = battery.percentage,
              (0...100).contains(percent) else { return nil }
        let status = combinedStatus(level: battery.level, status: battery.status)
        return LogitechDevice(
            name: api.name ?? api.product ?? "Logitech",
            wpid: "",
            kind: api.kind,
            percent: percent,
            status: status,
            isCharging: isCharging(from: status)
        )
    }

    /// `level + (status)` — e.g. `low (charging)`, matching the text output.
    private static func combinedStatus(level: String?, status: String?) -> String? {
        let l = level?.trimmingCharacters(in: .whitespaces)
        let s = status?.trimmingCharacters(in: .whitespaces)
        switch (l?.isEmpty == false ? l : nil, s?.isEmpty == false ? s : nil) {
        case let (l?, s?): return "\(l) (\(s))"
        case let (l?, nil): return l
        case let (nil, s?): return s
        default: return nil
        }
    }

    // MARK: - `openlogi list` text parsing

    private static func readList() -> LogitechReadOutcome {
        guard let result = run([openlogiPath, "list"], timeout: subprocessTimeout) else {
            return .failed("openlogi 无响应")
        }
        if result.timedOut {
            return .failed("openlogi list 超时（\(Int(subprocessTimeout)) 秒）")
        }
        if result.exitCode != 0 {
            let tail = result.text
                .split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .last(where: { !$0.isEmpty })
            return .failed(tail ?? "openlogi 退出码 \(result.exitCode)")
        }

        let devices = parseList(result.text)
        if let mouse = devices.first(where: { ($0.kind ?? "").lowercased() == "mouse" }) {
            return .device(mouse)
        }
        if let first = devices.first {
            return .device(first)
        }
        return .noDevices
    }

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

            // Kind: the first token inside the parentheses, e.g. "(mouse, wpid=…)".
            var kind: String?
            if let km = s.firstMatch(of: #/\(([a-zA-Z]+),/#) {
                kind = String(km.output.1).lowercased()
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

            // Status: text after "battery=NN%". The line closes both the status
            // parentheses and the device wrapper, so `low (charging))` must come
            // back as `low (charging)` — drop the wrapper `)` and keep the pair.
            var status: String?
            if let afterIdx = s.range(of: "battery=") {
                let tail = String(s[afterIdx.upperBound...])
                if let pctIdx = tail.range(of: "%") {
                    var st = String(tail[pctIdx.upperBound...])
                        .trimmingCharacters(in: .whitespaces)
                    while st.hasSuffix(")") { st.removeLast() }
                    st = st.trimmingCharacters(in: .whitespaces)
                    let opens = st.filter { $0 == "(" }.count
                    let closes = st.filter { $0 == ")" }.count
                    if opens > closes {
                        st += String(repeating: ")", count: opens - closes)
                    }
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
                kind: kind,
                percent: percent,
                status: status,
                isCharging: isCharging(from: status)
            ))
        }
        return devices
    }

    // MARK: - Subprocess helper

    struct ProcessResult {
        let text: String
        let exitCode: Int32
        let timedOut: Bool
    }

    /// Runs a helper synchronously with a hard deadline.
    ///
    /// This deliberately avoids `Process` + `readDataToEndOfFile` on a dispatch
    /// queue: in 1.3.2 that leaked one permanently blocked thread per timeout
    /// (`waitUntilExit` never returned after `terminate()`), and 64 of them
    /// exhausted the global utility queue, so every later read timed out and the
    /// mouse ring went blank until the app was restarted.
    static func run(_ args: [String], timeout: TimeInterval = 5) -> ProcessResult? {
        guard let executable = args.first else { return nil }
        return spawn(executable, Array(args.dropFirst()), timeout: timeout)
    }

    private static func spawn(_ executable: String, _ arguments: [String], timeout: TimeInterval) -> ProcessResult? {
        guard FileManager.default.fileExists(atPath: executable) else { return nil }

        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { return nil }
        let readFD = fds[0]
        let writeFD = fds[1]

        var fileActions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&fileActions) == 0 else {
            close(readFD); close(writeFD)
            return nil
        }
        posix_spawn_file_actions_adddup2(&fileActions, writeFD, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, writeFD, STDERR_FILENO)
        posix_spawn_file_actions_addclose(&fileActions, readFD)
        posix_spawn_file_actions_addclose(&fileActions, writeFD)
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        var argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) }
        argv.append(nil)
        defer { for case let pointer? in argv { free(pointer) } }

        var pid: pid_t = 0
        let spawnResult = posix_spawn(&pid, executable, &fileActions, nil, &argv, environ)
        close(writeFD)
        guard spawnResult == 0, pid > 0 else {
            close(readFD)
            return nil
        }

        var collected = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var reachedEOF = false
        let deadline = Date().addingTimeInterval(timeout)

        readLoop: while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }

            var descriptor = pollfd(fd: readFD, events: Int16(POLLIN), revents: 0)
            let slice = Int32(max(1, min(remaining, 1.0) * 1000))
            let ready = poll(&descriptor, 1, slice)
            if ready == 0 { continue }
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }

            let count = Darwin.read(readFD, &buffer, buffer.count)
            if count > 0 {
                collected.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                reachedEOF = true
                break readLoop
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }

        var timedOut = false
        if !reachedEOF {
            timedOut = true
            // SIGTERM is not enough: a wedged agent helper ignores it. SIGKILL
            // always works, and waitpid below reaps it deterministically.
            kill(pid, SIGKILL)

            // Drain whatever is already buffered so the final read is complete.
            let drainDeadline = Date().addingTimeInterval(1)
            while Date() < drainDeadline {
                var descriptor = pollfd(fd: readFD, events: Int16(POLLIN), revents: 0)
                let ready = poll(&descriptor, 1, 100)
                if ready == 0 { continue }
                if ready < 0 {
                    if errno == EINTR { continue }
                    break
                }
                let count = Darwin.read(readFD, &buffer, buffer.count)
                if count > 0 {
                    collected.append(contentsOf: buffer[0..<count])
                } else {
                    break
                }
            }
        }
        close(readFD)

        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 {
            if errno != EINTR { break }
        }

        let exitCode: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : -1
        return ProcessResult(
            text: String(data: collected, encoding: .utf8) ?? "",
            exitCode: exitCode,
            timedOut: timedOut
        )
    }
}
