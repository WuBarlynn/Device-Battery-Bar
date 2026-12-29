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
/// All samples are retained permanently.
/// Default location: `~/Library/Application Support/Device Battery Bar/battery-history.sqlite`.
public final class BatteryHistoryStore: @unchecked Sendable {
    public static let defaultFolderName = "Device Battery Bar"
    public static let defaultFileName = "battery-history.sqlite"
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
            sqlite3_busy_timeout(handle, 5000)
            // WAL plus full synchronization keeps committed samples safe across crashes.
            // If WAL is unsupported, SQLite keeps its existing rollback journal.
            try execLocked("""
                PRAGMA journal_mode=WAL;
                PRAGMA synchronous=FULL;
                PRAGMA fullfsync=ON;
                PRAGMA checkpoint_fullfsync=ON;
                BEGIN IMMEDIATE;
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
                COMMIT;
                """)
        } catch {
            sqlite3_exec(handle, "ROLLBACK", nil, nil, nil)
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
        try execLocked("BEGIN IMMEDIATE")
        do {
            let previous = try latestLocked(deviceKind: proposal.deviceKind)
            let recordedAt = proposal.sampledAt ?? now
            guard BatterySampleFilter.shouldRecord(proposal, previous: previous, now: recordedAt),
                  let percent = proposal.percent else {
                try execLocked("ROLLBACK")
                return nil
            }
            if let previous,
               previous.percent == percent,
               abs(previous.recordedAt.timeIntervalSince(recordedAt)) < 0.001 {
                try execLocked("ROLLBACK")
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
            sqlite3_bind_double(stmt, 5, recordedAt.timeIntervalSince1970)
            try stepDoneLocked(stmt)
            let id = sqlite3_last_insert_rowid(try handle())
            try execLocked("COMMIT")
            return BatteryHistorySample(
                id: id,
                deviceKind: proposal.deviceKind,
                deviceName: proposal.deviceName,
                percent: percent,
                isCharging: proposal.isCharging,
                recordedAt: recordedAt
            )
        } catch {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    public func samples(deviceKind: String, from: Date, to: Date) throws -> [BatteryHistorySample] {
        try query(deviceKind: deviceKind, from: from, to: to, inclusive: true)
    }

    public func samples(deviceKind: String, period: BatteryHistoryPeriod) throws -> [BatteryHistorySample] {
        try query(deviceKind: deviceKind, from: period.start, to: period.end, inclusive: period.endInclusive)
    }

    private func query(deviceKind: String, from: Date, to: Date, inclusive: Bool) throws -> [BatteryHistorySample] {
        lock.lock()
        defer { lock.unlock() }
        let op = inclusive ? "<=" : "<"
        let stmt = try prepareLocked("""
            SELECT id, device_kind, device_name, percent, is_charging, recorded_at
            FROM battery_samples
            WHERE device_kind = ? AND recorded_at >= ? AND recorded_at \(op) ?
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

    public func earliest(deviceKind: String) throws -> BatteryHistorySample? {
        try single(deviceKind: deviceKind, condition: "", order: "ASC", before: nil)
    }

    public func previous(deviceKind: String, before: Date) throws -> BatteryHistorySample? {
        try single(deviceKind: deviceKind, condition: "AND recorded_at < ?", order: "DESC", before: before)
    }

    public func totalCount() throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try prepareLocked("SELECT COUNT(*) FROM battery_samples")
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw sqliteErrorLocked() }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    /// Consistent online snapshot, including committed WAL contents.
    public func backup(to destination: URL) throws {
        lock.lock()
        defer { lock.unlock() }
        let live = databaseURL.resolvingSymlinksInPath().standardizedFileURL
        let target = destination.resolvingSymlinksInPath().standardizedFileURL
        let protected = [live.path, live.path + "-wal", live.path + "-shm"]
        let fm = FileManager.default
        let targetAttrs = try? fm.attributesOfItem(atPath: target.path)
        let sameFile = protected.contains { path in
            if path.lowercased() == target.path.lowercased() { return true }
            guard let a = try? fm.attributesOfItem(atPath: path), let b = targetAttrs,
                  let an = a[.systemFileNumber] as? NSNumber,
                  let bn = b[.systemFileNumber] as? NSNumber else { return false }
            return an == bn && (a[.systemNumber] as? NSNumber) == (b[.systemNumber] as? NSNumber)
        }
        guard !sameFile else {
            throw BatteryHistoryError.sqlite(SQLITE_MISUSE, "不能覆盖正在使用的数据库")
        }
        let temp = destination.deletingLastPathComponent()
            .appendingPathComponent(".battery-backup-\(UUID().uuidString).sqlite")
        defer { try? fm.removeItem(at: temp) }

        var out: OpaquePointer?
        let opened = sqlite3_open_v2(temp.path, &out, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil)
        guard opened == SQLITE_OK, let out else {
            if let out { sqlite3_close(out) }
            throw BatteryHistoryError.openFailed(temp.path)
        }
        var closed = false
        defer { if !closed { sqlite3_close(out) } }
        guard let backup = sqlite3_backup_init(out, "main", try handle(), "main") else {
            throw BatteryHistoryError.sqlite(sqlite3_errcode(out), String(cString: sqlite3_errmsg(out)))
        }
        let step = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard step == SQLITE_DONE else {
            throw BatteryHistoryError.sqlite(step, String(cString: sqlite3_errmsg(out)))
        }
        guard finish == SQLITE_OK else {
            throw BatteryHistoryError.sqlite(finish, String(cString: sqlite3_errmsg(out)))
        }
        // A portable backup should be a single self-contained file.
        let mode = sqlite3_exec(out, "PRAGMA journal_mode=DELETE;", nil, nil, nil)
        guard mode == SQLITE_OK else {
            throw BatteryHistoryError.sqlite(mode, String(cString: sqlite3_errmsg(out)))
        }
        sqlite3_close(out)
        closed = true
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: temp)
        } else {
            try fm.moveItem(at: temp, to: destination)
        }
    }

    private func single(deviceKind: String, condition: String, order: String, before: Date?) throws -> BatteryHistorySample? {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try prepareLocked("""
            SELECT id, device_kind, device_name, percent, is_charging, recorded_at
            FROM battery_samples
            WHERE device_kind = ? \(condition)
            ORDER BY recorded_at \(order), id \(order)
            LIMIT 1
            """)
        defer { sqlite3_finalize(stmt) }
        try bindTextLocked(stmt, 1, deviceKind)
        if let before { sqlite3_bind_double(stmt, 2, before.timeIntervalSince1970) }
        let status = sqlite3_step(stmt)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw sqliteErrorLocked() }
        return rowLocked(stmt)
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
