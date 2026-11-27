import Foundation
import SQLite3

public enum BatteryHistoryError: Error, CustomStringConvertible {
    case openFailed(String)
    case sqlite(Int32, String)

    public var description: String {
        switch self {
        case .openFailed(let message):
            return "Failed to open battery history database: \(message)"
        case .sqlite(let code, let message):
            return "SQLite error \(code): \(message)"
        }
    }
}

/// Local SQLite store for per-device battery samples.
///
/// Default location: `~/Library/Application Support/Device Battery Bar/battery-history.sqlite`.
public final class BatteryHistoryStore: @unchecked Sendable {
    public static let defaultFolderName = "Device Battery Bar"
    public static let defaultFileName = "battery-history.sqlite"
    /// Samples older than this are pruned after each successful insert.
    public static let retentionInterval: TimeInterval = 90 * 24 * 60 * 60

    public let databaseURL: URL
    private var db: OpaquePointer?
    private let lock = NSLock()
    private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public static func defaultDatabaseURL() -> URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let folder = (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
            .flatMap { $0.isEmpty ? nil : $0 }
            ?? defaultFolderName
        return root
            .appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent(defaultFileName)
    }

    public init(databaseURL: URL) throws {
        self.databaseURL = databaseURL
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let status = databaseURL.path.withCString { path in
            sqlite3_open_v2(path, &handle, flags, nil)
        }
        guard status == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            throw BatteryHistoryError.openFailed(databaseURL.path)
        }
        db = handle
        do {
            try execLocked("""
                CREATE TABLE IF NOT EXISTS battery_samples (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    device_kind TEXT NOT NULL,
                    device_name TEXT NOT NULL,
                    percent INTEGER NOT NULL,
                    is_charging INTEGER NOT NULL DEFAULT 0,
                    recorded_at REAL NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_battery_samples_kind_time
                    ON battery_samples(device_kind, recorded_at);
                """)
        } catch {
            sqlite3_close(handle)
            db = nil
            throw error
        }
    }

    deinit {
        lock.lock()
        if let db {
            sqlite3_close(db)
        }
        self.db = nil
        lock.unlock()
    }

    /// Applies the sample filter and, if the reading is accepted, inserts a row.
    /// Returns the new sample, or `nil` when the reading was skipped.
    @discardableResult
    public func record(_ proposal: BatterySampleProposal, now: Date = Date()) throws -> BatteryHistorySample? {
        lock.lock()
        defer { lock.unlock() }
        let previous = try latestLocked(deviceKind: proposal.deviceKind)
        guard BatterySampleFilter.shouldRecord(proposal, previous: previous, now: now),
              let percent = proposal.percent else {
            return nil
        }
        let stmt = try prepareLocked("""
            INSERT INTO battery_samples (device_kind, device_name, percent, is_charging, recorded_at)
            VALUES (?, ?, ?, ?, ?)
            """)
        defer { sqlite3_finalize(stmt) }
        try bindTextLocked(stmt, 1, proposal.deviceKind)
        try bindTextLocked(stmt, 2, proposal.deviceName)
        sqlite3_bind_int(stmt, 3, Int32(percent))
        sqlite3_bind_int(stmt, 4, proposal.isCharging ? 1 : 0)
        sqlite3_bind_double(stmt, 5, now.timeIntervalSince1970)
        try stepDoneLocked(stmt)
        let id = sqlite3_last_insert_rowid(try handle())
        try pruneLocked(now: now)
        return BatteryHistorySample(
            id: id,
            deviceKind: proposal.deviceKind,
            deviceName: proposal.deviceName,
            percent: percent,
            isCharging: proposal.isCharging,
            recordedAt: now
        )
    }

    public func samples(deviceKind: String, from: Date, to: Date) throws -> [BatteryHistorySample] {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try prepareLocked("""
            SELECT id, device_kind, device_name, percent, is_charging, recorded_at
            FROM battery_samples
            WHERE device_kind = ? AND recorded_at >= ? AND recorded_at <= ?
            ORDER BY recorded_at ASC, id ASC
            """)
        defer { sqlite3_finalize(stmt) }
        try bindTextLocked(stmt, 1, deviceKind)
        sqlite3_bind_double(stmt, 2, from.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 3, to.timeIntervalSince1970)
        var rows: [BatteryHistorySample] = []
        while true {
            let status = sqlite3_step(stmt)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW, let row = rowLocked(stmt) else {
                throw sqliteErrorLocked()
            }
            rows.append(row)
        }
        return rows
    }

    public func latest(deviceKind: String) throws -> BatteryHistorySample? {
        lock.lock()
        defer { lock.unlock() }
        return try latestLocked(deviceKind: deviceKind)
    }

    // MARK: - Private (caller must hold `lock`)

    private func latestLocked(deviceKind: String) throws -> BatteryHistorySample? {
        let stmt = try prepareLocked("""
            SELECT id, device_kind, device_name, percent, is_charging, recorded_at
            FROM battery_samples
            WHERE device_kind = ?
            ORDER BY recorded_at DESC, id DESC
            LIMIT 1
            """)
        defer { sqlite3_finalize(stmt) }
        try bindTextLocked(stmt, 1, deviceKind)
        let status = sqlite3_step(stmt)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw sqliteErrorLocked() }
        return rowLocked(stmt)
    }

    private func pruneLocked(now: Date) throws {
        let cutoff = now.addingTimeInterval(-Self.retentionInterval)
        let stmt = try prepareLocked("DELETE FROM battery_samples WHERE recorded_at < ?")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, cutoff.timeIntervalSince1970)
        try stepDoneLocked(stmt)
    }

    private func handle() throws -> OpaquePointer {
        guard let db else { throw BatteryHistoryError.openFailed("database is closed") }
        return db
    }

    private func execLocked(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(try handle(), sql, nil, nil, &err)
        if let err {
            let message = String(cString: err)
            sqlite3_free(err)
            if status != SQLITE_OK {
                throw BatteryHistoryError.sqlite(status, message)
            }
        } else if status != SQLITE_OK {
            throw sqliteErrorLocked()
        }
    }

    private func prepareLocked(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        let status = sqlite3_prepare_v2(try handle(), sql, -1, &stmt, nil)
        guard status == SQLITE_OK, let stmt else {
            throw sqliteErrorLocked()
        }
        return stmt
    }

    private func bindTextLocked(_ stmt: OpaquePointer, _ index: Int32, _ value: String) throws {
        let status = value.withCString { ptr in
            sqlite3_bind_text(stmt, index, ptr, -1, sqliteTransient)
        }
        if status != SQLITE_OK { throw sqliteErrorLocked() }
    }

    private func stepDoneLocked(_ stmt: OpaquePointer) throws {
        let status = sqlite3_step(stmt)
        if status != SQLITE_DONE { throw sqliteErrorLocked() }
    }

    private func rowLocked(_ stmt: OpaquePointer) -> BatteryHistorySample? {
        guard let kindPtr = sqlite3_column_text(stmt, 1),
              let namePtr = sqlite3_column_text(stmt, 2) else {
            return nil
        }
        return BatteryHistorySample(
            id: sqlite3_column_int64(stmt, 0),
            deviceKind: String(cString: kindPtr),
            deviceName: String(cString: namePtr),
            percent: Int(sqlite3_column_int(stmt, 3)),
            isCharging: sqlite3_column_int(stmt, 4) != 0,
            recordedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
        )
    }

    private func sqliteErrorLocked() -> BatteryHistoryError {
        guard let db else { return .openFailed("database is closed") }
        return .sqlite(sqlite3_errcode(db), String(cString: sqlite3_errmsg(db)))
    }
}
