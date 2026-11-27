import Foundation
import SQLite3

/// One persisted battery sample.
struct BatteryReading: Identifiable, Equatable, Sendable {
    let id: Int64
    let device: DeviceKind
    let percent: Int
    let isCharging: Bool
    let recordedAt: Date
}

/// Local SQLite store for per-device battery history.
///
/// Path: `~/Library/Application Support/DeviceBatteryBar/battery_history.sqlite`
///
/// Recording rules (aligned with the 429b353 / NuPhy gauge-artefact handling):
/// - Skip nil / missing / out-of-range samples.
/// - Keyboard: only 1...100 (0 is never a valid BAS reading).
/// - Mouse: 0...100, but a sudden plunge to 0% that cannot be a realistic
///   discharge since the previous *stored* sample is skipped. A gradual
///   approach to 0 (previous already near empty) is kept.
final class BatteryHistoryStore: @unchecked Sendable {
    static let shared = BatteryHistoryStore()

    /// Folder name under Application Support.
    static let supportFolderName = "DeviceBatteryBar"
    static let databaseFileName = "battery_history.sqlite"

    /// Absolute path of the SQLite file (created on first use).
    var databasePath: String { dbURL.path }

    private let dbURL: URL
    private var db: OpaquePointer?
    private let lock = NSLock()

    /// Max % drop toward 0 that one poll interval can justify.
    /// Keyboards/mice do not empty from e.g. 40% → 0% between two polls.
    static let maxPlausibleDropToZero: Int = 5

    init(databaseURL: URL? = nil) {
        if let databaseURL {
            self.dbURL = databaseURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            let dir = base.appendingPathComponent(Self.supportFolderName, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.dbURL = dir.appendingPathComponent(Self.databaseFileName)
        }
        openAndMigrate()
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    // MARK: - Accept / filter

    /// Whether `percent` should be written for `device`, given the last stored sample.
    static func shouldAccept(
        device: DeviceKind,
        percent: Int,
        previousStored: (percent: Int, at: Date)?
    ) -> Bool {
        switch device {
        case .keyboard:
            // Same rule as NuPhyBatteryService.isValid / BatteryMonitor.holdingLastGood.
            guard (1...100).contains(percent) else { return false }
        case .mouse:
            guard (0...100).contains(percent) else { return false }
        }

        // Spurious drop-to-0: previous was meaningfully above empty, new is 0.
        if percent == 0, let prev = previousStored, prev.percent > Self.maxPlausibleDropToZero {
            return false
        }
        return true
    }

    // MARK: - Record

    /// Record a sample if it passes the filter. Returns true when a row was inserted.
    @discardableResult
    func record(device: DeviceKind, percent: Int, isCharging: Bool, at date: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        let previous = latestUnlocked(device: device)
        let prevTuple = previous.map { (percent: $0.percent, at: $0.recordedAt) }
        guard Self.shouldAccept(device: device, percent: percent, previousStored: prevTuple) else {
            return false
        }

        let sql = """
        INSERT INTO battery_readings (device_kind, percent, is_charging, recorded_at)
        VALUES (?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, device.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt, 2, Int32(percent))
        sqlite3_bind_int(stmt, 3, isCharging ? 1 : 0)
        sqlite3_bind_double(stmt, 4, date.timeIntervalSince1970)

        return sqlite3_step(stmt) == SQLITE_DONE
    }

    // MARK: - Query

    func readings(device: DeviceKind?, since: Date, limit: Int = 5_000) -> [BatteryReading] {
        lock.lock()
        defer { lock.unlock() }

        var sql = """
        SELECT id, device_kind, percent, is_charging, recorded_at
        FROM battery_readings
        WHERE recorded_at >= ?
        """
        if device != nil {
            sql += " AND device_kind = ?"
        }
        sql += " ORDER BY recorded_at ASC LIMIT ?;"

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        var index: Int32 = 1
        sqlite3_bind_double(stmt, index, since.timeIntervalSince1970)
        index += 1
        if let device {
            sqlite3_bind_text(stmt, index, device.rawValue, -1, SQLITE_TRANSIENT)
            index += 1
        }
        sqlite3_bind_int(stmt, index, Int32(limit))

        var rows: [BatteryReading] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = sqlite3_column_int64(stmt, 0)
            guard let kindPtr = sqlite3_column_text(stmt, 1) else { continue }
            let kindStr = String(cString: kindPtr)
            guard let kind = DeviceKind(rawValue: kindStr) else { continue }
            let percent = Int(sqlite3_column_int(stmt, 2))
            let charging = sqlite3_column_int(stmt, 3) != 0
            let at = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
            rows.append(BatteryReading(
                id: id,
                device: kind,
                percent: percent,
                isCharging: charging,
                recordedAt: at
            ))
        }
        return rows
    }

    func latest(device: DeviceKind) -> BatteryReading? {
        lock.lock()
        defer { lock.unlock() }
        return latestUnlocked(device: device)
    }

    /// Drop samples older than `days` (default 90). Best-effort housekeeping.
    func pruneOlderThan(days: Int = 90) {
        lock.lock()
        defer { lock.unlock() }
        let cutoff = Date().addingTimeInterval(-TimeInterval(days) * 24 * 3600)
        let sql = "DELETE FROM battery_readings WHERE recorded_at < ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, cutoff.timeIntervalSince1970)
        _ = sqlite3_step(stmt)
    }

    // MARK: - SQLite setup

    private func openAndMigrate() {
        if sqlite3_open(dbURL.path, &db) != SQLITE_OK {
            db = nil
            return
        }
        // WAL is nicer for a long-lived menu-bar process.
        _ = exec("PRAGMA journal_mode=WAL;")
        _ = exec("PRAGMA synchronous=NORMAL;")
        _ = exec("""
        CREATE TABLE IF NOT EXISTS battery_readings (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            device_kind TEXT NOT NULL,
            percent INTEGER NOT NULL,
            is_charging INTEGER NOT NULL DEFAULT 0,
            recorded_at REAL NOT NULL
        );
        """)
        _ = exec("""
        CREATE INDEX IF NOT EXISTS idx_readings_device_time
        ON battery_readings(device_kind, recorded_at);
        """)
    }

    private func exec(_ sql: String) -> Bool {
        guard let db else { return false }
        return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private func latestUnlocked(device: DeviceKind) -> BatteryReading? {
        let sql = """
        SELECT id, device_kind, percent, is_charging, recorded_at
        FROM battery_readings
        WHERE device_kind = ?
        ORDER BY recorded_at DESC
        LIMIT 1;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, device.rawValue, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        let id = sqlite3_column_int64(stmt, 0)
        let percent = Int(sqlite3_column_int(stmt, 2))
        let charging = sqlite3_column_int(stmt, 3) != 0
        let at = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
        return BatteryReading(
            id: id,
            device: device,
            percent: percent,
            isCharging: charging,
            recordedAt: at
        )
    }
}

/// SQLite wants a destructor pointer for transient UTF-8 bindings.
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
