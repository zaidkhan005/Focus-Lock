import Foundation
import CSQLite

// MARK: - SQLite wrapper

public struct SQLiteError: Error, LocalizedError {
    public let code: Int32
    public let message: String
    public let sql: String?

    public var errorDescription: String? {
        if let sql = sql {
            return "SQLite error \(code): \(message) [\(sql)]"
        }
        return "SQLite error \(code): \(message)"
    }
}

public enum SQLValue: Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)

    public static func from(_ int: Int) -> SQLValue { .integer(Int64(int)) }
    public static func from(_ date: Date?) -> SQLValue {
        guard let date = date else { return .null }
        return .real(date.timeIntervalSince1970)
    }

    public var intValue: Int64? {
        switch self {
        case .integer(let value): return value
        case .real(let value): return Int64(value)
        default: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .real(let value): return value
        case .integer(let value): return Double(value)
        default: return nil
        }
    }

    public var stringValue: String? {
        if case .text(let value) = self { return value }
        return nil
    }

    public var dataValue: Data? {
        if case .blob(let value) = self { return value }
        return nil
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Minimal wrapper around the vendored SQLite library. All statements use
/// bound parameters. Connections are serialized with SQLITE_OPEN_FULLMUTEX.
public final class SQLiteDatabase {
    private var handle: OpaquePointer?
    public let path: String
    private let lock = NSRecursiveLock()
    private var transactionDepth = 0

    public init(path: String) throws {
        self.path = path
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &db, flags, nil)
        guard rc == SQLITE_OK, let opened = db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unable to open database"
            if let db = db { sqlite3_close_v2(db) }
            throw SQLiteError(code: rc, message: message, sql: nil)
        }
        self.handle = opened
        sqlite3_busy_timeout(opened, 5000)
        try executeScript("PRAGMA foreign_keys = ON;")
        if path != ":memory:" {
            try executeScript("PRAGMA journal_mode = WAL;")
            try executeScript("PRAGMA synchronous = FULL;")
        }
    }

    deinit {
        if let handle = handle {
            sqlite3_close_v2(handle)
        }
    }

    private func error(_ code: Int32, sql: String?) -> SQLiteError {
        let message: String
        if let handle = handle {
            message = String(cString: sqlite3_errmsg(handle))
        } else {
            message = "database is closed"
        }
        return SQLiteError(code: code, message: message, sql: sql)
    }

    /// Runs one or more SQL statements without parameters.
    public func executeScript(_ sql: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let handle = handle else { throw error(SQLITE_MISUSE, sql: sql) }
        var errorMessage: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        if rc != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? "unknown error"
            if let errorMessage = errorMessage { sqlite3_free(errorMessage) }
            throw SQLiteError(code: rc, message: message, sql: sql)
        }
        if let errorMessage = errorMessage { sqlite3_free(errorMessage) }
    }

    private func bind(_ stmt: OpaquePointer, _ values: [SQLValue], sql: String) throws {
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let rc: Int32
            switch value {
            case .null:
                rc = sqlite3_bind_null(stmt, index)
            case .integer(let number):
                rc = sqlite3_bind_int64(stmt, index, number)
            case .real(let number):
                rc = sqlite3_bind_double(stmt, index, number)
            case .text(let text):
                rc = sqlite3_bind_text(stmt, index, text, -1, sqliteTransient)
            case .blob(let data):
                if data.isEmpty {
                    rc = sqlite3_bind_zeroblob(stmt, index, 0)
                } else {
                    rc = data.withUnsafeBytes { buffer in
                        sqlite3_bind_blob(stmt, index, buffer.baseAddress, Int32(data.count), sqliteTransient)
                    }
                }
            }
            if rc != SQLITE_OK {
                throw error(rc, sql: sql)
            }
        }
    }

    /// Runs a statement that returns no rows.
    public func execute(_ sql: String, _ binds: [SQLValue] = []) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let handle = handle else { throw error(SQLITE_MISUSE, sql: sql) }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let prepared = stmt else {
            throw error(rc, sql: sql)
        }
        defer { sqlite3_finalize(prepared) }
        try bind(prepared, binds, sql: sql)
        while true {
            let step = sqlite3_step(prepared)
            if step == SQLITE_DONE { break }
            if step == SQLITE_ROW { continue }
            throw error(step, sql: sql)
        }
    }

    /// Runs a query and returns all rows.
    public func query(_ sql: String, _ binds: [SQLValue] = []) throws -> [[SQLValue]] {
        lock.lock()
        defer { lock.unlock() }
        guard let handle = handle else { throw error(SQLITE_MISUSE, sql: sql) }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let prepared = stmt else {
            throw error(rc, sql: sql)
        }
        defer { sqlite3_finalize(prepared) }
        try bind(prepared, binds, sql: sql)
        var rows: [[SQLValue]] = []
        while true {
            let step = sqlite3_step(prepared)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw error(step, sql: sql) }
            let columnCount = sqlite3_column_count(prepared)
            var row: [SQLValue] = []
            row.reserveCapacity(Int(columnCount))
            for column in 0..<columnCount {
                switch sqlite3_column_type(prepared, column) {
                case SQLITE_INTEGER:
                    row.append(.integer(sqlite3_column_int64(prepared, column)))
                case SQLITE_FLOAT:
                    row.append(.real(sqlite3_column_double(prepared, column)))
                case SQLITE_TEXT:
                    if let cString = sqlite3_column_text(prepared, column) {
                        row.append(.text(String(cString: cString)))
                    } else {
                        row.append(.text(""))
                    }
                case SQLITE_BLOB:
                    let count = Int(sqlite3_column_bytes(prepared, column))
                    if count > 0, let bytes = sqlite3_column_blob(prepared, column) {
                        row.append(.blob(Data(bytes: bytes, count: count)))
                    } else {
                        row.append(.blob(Data()))
                    }
                default:
                    row.append(.null)
                }
            }
            rows.append(row)
        }
        return rows
    }

    /// Runs `body` inside an immediate transaction. Uses savepoints when
    /// already inside a transaction, so nested calls are safe.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        let isOuter = transactionDepth == 0
        let savepointName = "fl_sp_\(transactionDepth)"
        if isOuter {
            try execute("BEGIN IMMEDIATE;")
        } else {
            try execute("SAVEPOINT \(savepointName);")
        }
        transactionDepth += 1
        do {
            let result = try body()
            transactionDepth -= 1
            if isOuter {
                try execute("COMMIT;")
            } else {
                try execute("RELEASE SAVEPOINT \(savepointName);")
            }
            return result
        } catch {
            transactionDepth -= 1
            if isOuter {
                try? execute("ROLLBACK;")
            } else {
                try? execute("ROLLBACK TO SAVEPOINT \(savepointName);")
                try? execute("RELEASE SAVEPOINT \(savepointName);")
            }
            throw error
        }
    }

    public var lastInsertRowID: Int64? {
        lock.lock()
        defer { lock.unlock() }
        guard let handle = handle else { return nil }
        return sqlite3_last_insert_rowid(handle)
    }

    /// Runs SQLite's integrity check. Returns nil when the database is ok,
    /// otherwise the first problem reported.
    public func integrityCheck() throws -> String? {
        let rows = try query("PRAGMA integrity_check;")
        guard let first = rows.first?.first?.stringValue else { return "integrity_check returned no result" }
        return first == "ok" ? nil : first
    }
}

// MARK: - CRC32 (corruption detection for the active-session mirror)

enum CRC32 {
    private static let table: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for index in 0..<256 {
            var value = UInt32(index)
            for _ in 0..<8 {
                if value & 1 == 1 {
                    value = 0xEDB88320 ^ (value >> 1)
                } else {
                    value >>= 1
                }
            }
            table[index] = value
        }
        return table
    }()

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            let index = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = table[index] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }
}

// MARK: - JSON coding

enum JSONCodec {
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(type, from: data)
    }
}

// MARK: - Active session load result

public enum ActiveSessionLoad: Equatable {
    case none
    /// A valid record. `recoveredFromBackup` is true when the primary copy was
    /// damaged and the mirror copy was used.
    case active(SessionRecord, recoveredFromBackup: Bool)
    /// Both the primary and the mirror copy are unreadable. The caller must
    /// fail closed: report the failure, do not claim enforcement, and keep
    /// restrictions until an administrator performs emergency recovery.
    case corrupt
}

// MARK: - Store

/// Local SQLite store for profiles, rules, schedules, sessions, logs,
/// curiosity captures and dependency suggestions. All data stays on the Mac.
public final class FocusLockStore {
    public let database: SQLiteDatabase
    public let path: String

    public init(path: String) throws {
        self.path = path
        self.database = try SQLiteDatabase(path: path)
        try migrate()
    }

    private func migrate() throws {
        try database.executeScript("""
        CREATE TABLE IF NOT EXISTS schema_version (
            version INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS profiles (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            updated_at REAL NOT NULL,
            data BLOB NOT NULL
        );
        CREATE TABLE IF NOT EXISTS domain_groups (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            updated_at REAL NOT NULL,
            data BLOB NOT NULL
        );
        CREATE TABLE IF NOT EXISTS schedule_rules (
            id TEXT PRIMARY KEY,
            profile_id TEXT NOT NULL,
            data BLOB NOT NULL
        );
        CREATE TABLE IF NOT EXISTS holidays (
            id TEXT PRIMARY KEY,
            data BLOB NOT NULL
        );
        CREATE TABLE IF NOT EXISTS schedule_overrides (
            id TEXT PRIMARY KEY,
            data BLOB NOT NULL
        );
        CREATE TABLE IF NOT EXISTS active_session (
            slot INTEGER PRIMARY KEY CHECK (slot = 1),
            crc INTEGER NOT NULL,
            data BLOB NOT NULL
        );
        CREATE TABLE IF NOT EXISTS active_session_backup (
            slot INTEGER PRIMARY KEY CHECK (slot = 1),
            crc INTEGER NOT NULL,
            data BLOB NOT NULL
        );
        CREATE TABLE IF NOT EXISTS sessions (
            id TEXT PRIMARY KEY,
            profile_id TEXT NOT NULL,
            started_at REAL NOT NULL,
            ended_at REAL,
            state TEXT NOT NULL,
            data BLOB NOT NULL
        );
        CREATE TABLE IF NOT EXISTS logs (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp REAL NOT NULL,
            category TEXT NOT NULL,
            destination TEXT NOT NULL,
            result TEXT NOT NULL,
            profile_id TEXT,
            session_id TEXT,
            data BLOB NOT NULL
        );
        CREATE INDEX IF NOT EXISTS logs_timestamp ON logs(timestamp);
        CREATE TABLE IF NOT EXISTS curiosity (
            id TEXT PRIMARY KEY,
            created_at REAL NOT NULL,
            text TEXT NOT NULL,
            reviewed INTEGER NOT NULL,
            data BLOB NOT NULL
        );
        CREATE TABLE IF NOT EXISTS dependency_suggestions (
            id TEXT PRIMARY KEY,
            profile_id TEXT NOT NULL,
            host TEXT NOT NULL,
            status TEXT NOT NULL,
            last_seen REAL NOT NULL,
            data BLOB NOT NULL
        );
        CREATE TABLE IF NOT EXISTS settings (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        """)
        let rows = try database.query("SELECT version FROM schema_version LIMIT 1;")
        if rows.isEmpty {
            try database.execute("INSERT INTO schema_version(version) VALUES (?);", [.integer(1)])
        }
    }

    // MARK: Profiles

    public func saveProfile(_ profile: Profile) throws {
        let data = try JSONCodec.encode(profile)
        try database.execute(
            "INSERT INTO profiles(id, name, updated_at, data) VALUES (?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET name = excluded.name, updated_at = excluded.updated_at, data = excluded.data;",
            [.text(profile.id.uuidString), .text(profile.name), .real(profile.updatedAt.timeIntervalSince1970), .blob(data)]
        )
    }

    public func profile(id: UUID) throws -> Profile? {
        let rows = try database.query("SELECT data FROM profiles WHERE id = ?;", [.text(id.uuidString)])
        guard let data = rows.first?.first?.dataValue else { return nil }
        return try JSONCodec.decode(Profile.self, from: data)
    }

    public func allProfiles() throws -> [Profile] {
        let rows = try database.query("SELECT data FROM profiles ORDER BY name COLLATE NOCASE ASC;")
        return try rows.compactMap { row in
            guard let data = row.first?.dataValue else { return nil }
            return try JSONCodec.decode(Profile.self, from: data)
        }
    }

    public func deleteProfile(id: UUID) throws {
        try database.execute("DELETE FROM profiles WHERE id = ?;", [.text(id.uuidString)])
    }

    // MARK: Domain groups

    public func saveDomainGroup(_ group: DomainGroup) throws {
        let data = try JSONCodec.encode(group)
        try database.execute(
            "INSERT INTO domain_groups(id, name, updated_at, data) VALUES (?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET name = excluded.name, updated_at = excluded.updated_at, data = excluded.data;",
            [.text(group.id.uuidString), .text(group.name), .real(Date().timeIntervalSince1970), .blob(data)]
        )
    }

    public func allDomainGroups() throws -> [DomainGroup] {
        let rows = try database.query("SELECT data FROM domain_groups ORDER BY name COLLATE NOCASE ASC;")
        return try rows.compactMap { row in
            guard let data = row.first?.dataValue else { return nil }
            return try JSONCodec.decode(DomainGroup.self, from: data)
        }
    }

    public func deleteDomainGroup(id: UUID) throws {
        try database.execute("DELETE FROM domain_groups WHERE id = ?;", [.text(id.uuidString)])
    }

    // MARK: Schedule

    public func saveScheduleRule(_ rule: ScheduleRule) throws {
        let data = try JSONCodec.encode(rule)
        try database.execute(
            "INSERT INTO schedule_rules(id, profile_id, data) VALUES (?, ?, ?) ON CONFLICT(id) DO UPDATE SET profile_id = excluded.profile_id, data = excluded.data;",
            [.text(rule.id.uuidString), .text(rule.profileID.uuidString), .blob(data)]
        )
    }

    public func deleteScheduleRule(id: UUID) throws {
        try database.execute("DELETE FROM schedule_rules WHERE id = ?;", [.text(id.uuidString)])
    }

    public func allScheduleRules() throws -> [ScheduleRule] {
        let rows = try database.query("SELECT data FROM schedule_rules;")
        return try rows.compactMap { row in
            guard let data = row.first?.dataValue else { return nil }
            return try JSONCodec.decode(ScheduleRule.self, from: data)
        }
    }

    public func saveHoliday(_ holiday: Holiday) throws {
        let data = try JSONCodec.encode(holiday)
        try database.execute(
            "INSERT INTO holidays(id, data) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET data = excluded.data;",
            [.text(holiday.id.uuidString), .blob(data)]
        )
    }

    public func deleteHoliday(id: UUID) throws {
        try database.execute("DELETE FROM holidays WHERE id = ?;", [.text(id.uuidString)])
    }

    public func allHolidays() throws -> [Holiday] {
        let rows = try database.query("SELECT data FROM holidays;")
        return try rows.compactMap { row in
            guard let data = row.first?.dataValue else { return nil }
            return try JSONCodec.decode(Holiday.self, from: data)
        }
    }

    public func saveScheduleOverride(_ override: ScheduleOverride) throws {
        let data = try JSONCodec.encode(override)
        try database.execute(
            "INSERT INTO schedule_overrides(id, data) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET data = excluded.data;",
            [.text(override.id.uuidString), .blob(data)]
        )
    }

    public func deleteScheduleOverride(id: UUID) throws {
        try database.execute("DELETE FROM schedule_overrides WHERE id = ?;", [.text(id.uuidString)])
    }

    public func allScheduleOverrides() throws -> [ScheduleOverride] {
        let rows = try database.query("SELECT data FROM schedule_overrides;")
        return try rows.compactMap { row in
            guard let data = row.first?.dataValue else { return nil }
            return try JSONCodec.decode(ScheduleOverride.self, from: data)
        }
    }

    // MARK: Active session (dual copy + CRC)

    private func writeActiveCopy(table: String, data: Data) throws {
        let crc = Int64(CRC32.checksum(data))
        try database.execute(
            "INSERT INTO \(table)(slot, crc, data) VALUES (1, ?, ?) ON CONFLICT(slot) DO UPDATE SET crc = excluded.crc, data = excluded.data;",
            [.integer(crc), .blob(data)]
        )
    }

    private func readActiveCopy(table: String) throws -> (data: Data, valid: Bool)? {
        let rows = try database.query("SELECT crc, data FROM \(table) WHERE slot = 1;")
        guard let row = rows.first, row.count >= 2 else { return nil }
        guard let crc = row[0].intValue, let data = row[1].dataValue else { return nil }
        let valid = Int64(CRC32.checksum(data)) == crc
        return (data, valid)
    }

    /// Writes the active session to both the primary and mirror row in one
    /// transaction.
    public func saveActiveSession(_ record: SessionRecord) throws {
        let data = try JSONCodec.encode(record)
        try database.transaction {
            try writeActiveCopy(table: "active_session", data: data)
            try writeActiveCopy(table: "active_session_backup", data: data)
        }
    }

    /// Loads the active session. Falls back to the mirror copy when the
    /// primary copy is damaged. Returns `.corrupt` when neither copy can be
    /// read, so the caller can fail closed.
    public func loadActiveSession() throws -> ActiveSessionLoad {
        let primary = try readActiveCopy(table: "active_session")
        if let primary = primary, primary.valid, let record = try? JSONCodec.decode(SessionRecord.self, from: primary.data) {
            return .active(record, recoveredFromBackup: false)
        }
        let backup = try readActiveCopy(table: "active_session_backup")
        if let backup = backup, backup.valid, let record = try? JSONCodec.decode(SessionRecord.self, from: backup.data) {
            // Heal the primary copy.
            try database.transaction {
                try writeActiveCopy(table: "active_session", data: backup.data)
            }
            return .active(record, recoveredFromBackup: true)
        }
        if primary == nil && backup == nil {
            return .none
        }
        return .corrupt
    }

    /// Removes both active-session copies.
    public func clearActiveSession() throws {
        try database.transaction {
            try database.execute("DELETE FROM active_session;")
            try database.execute("DELETE FROM active_session_backup;")
        }
    }

    /// Completes a session: stores it in the history table and removes the
    /// active copies, in one transaction.
    public func finishSession(_ record: SessionRecord) throws {
        let data = try JSONCodec.encode(record)
        try database.transaction {
            try database.execute(
                "INSERT INTO sessions(id, profile_id, started_at, ended_at, state, data) VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET ended_at = excluded.ended_at, state = excluded.state, data = excluded.data;",
                [
                    .text(record.id.uuidString),
                    .text(record.profileID.uuidString),
                    .real(record.startedAtWall.timeIntervalSince1970),
                    .from(record.endedAtWall),
                    .text(record.state.rawValue),
                    .blob(data)
                ]
            )
            try database.execute("DELETE FROM active_session;")
            try database.execute("DELETE FROM active_session_backup;")
        }
    }

    public func allSessions() throws -> [SessionRecord] {
        let rows = try database.query("SELECT data FROM sessions ORDER BY started_at DESC;")
        return try rows.compactMap { row in
            guard let data = row.first?.dataValue else { return nil }
            return try JSONCodec.decode(SessionRecord.self, from: data)
        }
    }

    // MARK: Logs

    @discardableResult
    public func appendLog(_ entry: LogEntry) throws -> LogEntry {
        var stored = entry
        let data = try JSONCodec.encode(entry)
        try database.execute(
            "INSERT INTO logs(timestamp, category, destination, result, profile_id, session_id, data) VALUES (?, ?, ?, ?, ?, ?, ?);",
            [
                .real(entry.timestamp.timeIntervalSince1970),
                .text(entry.category.rawValue),
                .text(entry.destination),
                .text(entry.result.rawValue),
                entry.profileID.map { .text($0.uuidString) } ?? .null,
                entry.sessionID.map { .text($0.uuidString) } ?? .null,
                .blob(data)
            ]
        )
        stored.id = database.lastInsertRowID
        return stored
    }

    /// Returns log entries newest first, limited to `limit`.
    public func logs(filter: LogFilter = LogFilter(), limit: Int = 1000) throws -> [LogEntry] {
        var sql = "SELECT data FROM logs WHERE 1 = 1"
        var binds: [SQLValue] = []
        if let from = filter.from {
            sql += " AND timestamp >= ?"
            binds.append(.real(from.timeIntervalSince1970))
        }
        if let to = filter.to {
            sql += " AND timestamp <= ?"
            binds.append(.real(to.timeIntervalSince1970))
        }
        if let category = filter.category {
            sql += " AND category = ?"
            binds.append(.text(category.rawValue))
        }
        if let result = filter.result {
            sql += " AND result = ?"
            binds.append(.text(result.rawValue))
        }
        if let profileID = filter.profileID {
            sql += " AND profile_id = ?"
            binds.append(.text(profileID.uuidString))
        }
        if let sessionID = filter.sessionID {
            sql += " AND session_id = ?"
            binds.append(.text(sessionID.uuidString))
        }
        sql += " ORDER BY timestamp DESC, id DESC LIMIT ?;"
        binds.append(.integer(Int64(max(1, limit))))
        let rows = try database.query(sql, binds)
        return try rows.compactMap { row in
            guard let data = row.first?.dataValue else { return nil }
            return try JSONCodec.decode(LogEntry.self, from: data)
        }.filter { filter.matches($0) }
    }

    public func deleteLogs(before date: Date) throws {
        try database.execute("DELETE FROM logs WHERE timestamp < ?;", [.real(date.timeIntervalSince1970)])
    }

    public func deleteAllLogs() throws {
        try database.execute("DELETE FROM logs;")
    }

    // MARK: Curiosity

    public func saveCuriosity(_ item: CuriosityItem) throws {
        let data = try JSONCodec.encode(item)
        try database.execute(
            "INSERT INTO curiosity(id, created_at, text, reviewed, data) VALUES (?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET text = excluded.text, reviewed = excluded.reviewed, data = excluded.data;",
            [
                .text(item.id.uuidString),
                .real(item.createdAt.timeIntervalSince1970),
                .text(item.text),
                .integer(item.reviewed ? 1 : 0),
                .blob(data)
            ]
        )
    }

    public func curiosityItem(id: UUID) throws -> CuriosityItem? {
        let rows = try database.query("SELECT data FROM curiosity WHERE id = ?;", [.text(id.uuidString)])
        guard let data = rows.first?.first?.dataValue else { return nil }
        return try JSONCodec.decode(CuriosityItem.self, from: data)
    }

    public func allCuriosity() throws -> [CuriosityItem] {
        let rows = try database.query("SELECT data FROM curiosity ORDER BY created_at DESC;")
        return try rows.compactMap { row in
            guard let data = row.first?.dataValue else { return nil }
            return try JSONCodec.decode(CuriosityItem.self, from: data)
        }
    }

    public func deleteCuriosity(id: UUID) throws {
        try database.execute("DELETE FROM curiosity WHERE id = ?;", [.text(id.uuidString)])
    }

    // MARK: Dependency suggestions

    public func saveDependencySuggestion(_ suggestion: DependencySuggestion) throws {
        let data = try JSONCodec.encode(suggestion)
        try database.execute(
            "INSERT INTO dependency_suggestions(id, profile_id, host, status, last_seen, data) VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET status = excluded.status, last_seen = excluded.last_seen, data = excluded.data;",
            [
                .text(suggestion.id.uuidString),
                .text(suggestion.profileID.uuidString),
                .text(suggestion.host),
                .text(suggestion.status.rawValue),
                .real(suggestion.lastSeen.timeIntervalSince1970),
                .blob(data)
            ]
        )
    }

    public func allDependencySuggestions() throws -> [DependencySuggestion] {
        let rows = try database.query("SELECT data FROM dependency_suggestions ORDER BY last_seen DESC;")
        return try rows.compactMap { row in
            guard let data = row.first?.dataValue else { return nil }
            return try JSONCodec.decode(DependencySuggestion.self, from: data)
        }
    }

    public func dependencySuggestion(id: UUID) throws -> DependencySuggestion? {
        let rows = try database.query("SELECT data FROM dependency_suggestions WHERE id = ?;", [.text(id.uuidString)])
        guard let data = rows.first?.first?.dataValue else { return nil }
        return try JSONCodec.decode(DependencySuggestion.self, from: data)
    }

    public func deleteDependencySuggestion(id: UUID) throws {
        try database.execute("DELETE FROM dependency_suggestions WHERE id = ?;", [.text(id.uuidString)])
    }

    // MARK: Settings

    public func setSetting(key: String, value: String?) throws {
        if let value = value {
            try database.execute(
                "INSERT INTO settings(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;",
                [.text(key), .text(value)]
            )
        } else {
            try database.execute("DELETE FROM settings WHERE key = ?;", [.text(key)])
        }
    }

    public func setting(key: String) throws -> String? {
        let rows = try database.query("SELECT value FROM settings WHERE key = ?;", [.text(key)])
        return rows.first?.first?.stringValue
    }
}
