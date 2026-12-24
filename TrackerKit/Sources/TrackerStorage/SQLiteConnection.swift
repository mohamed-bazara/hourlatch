import Foundation
import SQLite3

/// Thin wrapper around one `sqlite3*` handle with a prepared-statement cache.
///
/// Not thread-safe on its own: `TrackerDatabase` serializes every access with a lock.
final class SQLiteConnection {
    let handle: OpaquePointer
    private var statementCache: [String: OpaquePointer] = [:]
    private var isOpen = true

    /// Opens (and creates, if needed) the database at `path`. Use ":memory:" for a private in-memory database.
    init(path: String) throws {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        let code = sqlite3_open_v2(path, &db, flags, nil)
        guard code == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "out of memory"
            sqlite3_close_v2(db)
            throw TrackerDatabaseError(kind: .sqlite, code: code, message: "open: \(message)")
        }
        sqlite3_extended_result_codes(db, 1)
        handle = db
    }

    deinit {
        close()
    }

    /// Finalizes all cached statements and closes the handle. Idempotent.
    func close() {
        guard isOpen else { return }
        isOpen = false
        for statement in statementCache.values {
            sqlite3_finalize(statement)
        }
        statementCache.removeAll()
        sqlite3_close_v2(handle)
    }

    // MARK: Errors

    func error(_ code: Int32, _ operation: String, sql: String? = nil) -> TrackerDatabaseError {
        var message = "\(operation): \(String(cString: sqlite3_errmsg(handle)))"
        if let sql {
            // SQL text only – values are always bound, so it never contains stored content.
            message += " [\(sql.prefix(60).replacingOccurrences(of: "\n", with: " "))]"
        }
        return TrackerDatabaseError(kind: .sqlite, code: code, message: message)
    }

    // MARK: Execution

    /// Runs one or more SQL statements without parameters (PRAGMAs, DDL, VACUUM).
    func execute(_ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let code = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        guard code == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
            sqlite3_free(errorMessage)
            throw TrackerDatabaseError(kind: .sqlite, code: code, message: "exec: \(message)")
        }
    }

    /// Prepares (or reuses) `sql`, binds `bindings` to its `?` parameters and hands the statement to `body`.
    /// The statement is always reset afterwards, so no read transaction stays open.
    func withStatement<T>(
        _ sql: String,
        _ bindings: [any SQLBindable],
        cache: Bool = true,
        _ body: (SQLiteStatement) throws -> T
    ) throws -> T {
        let statement = try prepare(sql, cache: cache)
        defer {
            if cache {
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
            } else {
                sqlite3_finalize(statement)
            }
        }
        for (offset, value) in bindings.enumerated() {
            let code = value.bind(to: statement, at: Int32(offset + 1))
            guard code == SQLITE_OK else { throw error(code, "bind", sql: sql) }
        }
        return try body(SQLiteStatement(handle: statement, connection: self, sql: sql))
    }

    /// Executes a statement to completion and returns the number of changed rows.
    @discardableResult
    func run(_ sql: String, _ bindings: [any SQLBindable] = [], cache: Bool = true) throws -> Int {
        try withStatement(sql, bindings, cache: cache) { statement in
            while try statement.step() {}
            return Int(sqlite3_changes(handle))
        }
    }

    /// Executes a query and maps every row; rows mapped to `nil` are skipped.
    func query<T>(_ sql: String, _ bindings: [any SQLBindable] = [], _ map: (SQLiteRow) throws -> T?) throws -> [T] {
        try withStatement(sql, bindings) { statement in
            var result: [T] = []
            while try statement.step() {
                if let value = try map(statement.row) {
                    result.append(value)
                }
            }
            return result
        }
    }

    /// First mapped row of a query that returns at most a few rows (always runs the statement to completion,
    /// which matters for `UPDATE … RETURNING`).
    func queryFirst<T>(_ sql: String, _ bindings: [any SQLBindable] = [], _ map: (SQLiteRow) throws -> T?) throws -> T? {
        try query(sql, bindings, map).first
    }

    var lastInsertRowID: Int64 {
        sqlite3_last_insert_rowid(handle)
    }

    /// Runs `body` inside `BEGIN IMMEDIATE … COMMIT`; rolls back on error. Nested calls join the outer transaction.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        guard sqlite3_get_autocommit(handle) != 0 else { return try body() }
        try run("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try run("COMMIT")
            return result
        } catch {
            if sqlite3_get_autocommit(handle) == 0 {
                _ = try? run("ROLLBACK")
            }
            throw error
        }
    }

    // MARK: Pragmas

    func userVersion() throws -> Int {
        try queryFirst("PRAGMA user_version") { $0.int(0) } ?? 0
    }

    func journalMode() throws -> String {
        try queryFirst("PRAGMA journal_mode") { $0.string(0) } ?? ""
    }

    /// Moves all WAL content into the main file and truncates the WAL to zero bytes,
    /// so deleted content does not linger there.
    func checkpointTruncate() throws {
        var logFrames: Int32 = 0
        var checkpointedFrames: Int32 = 0
        let code = sqlite3_wal_checkpoint_v2(handle, nil, SQLITE_CHECKPOINT_TRUNCATE, &logFrames, &checkpointedFrames)
        // SQLITE_BUSY only happens if another process holds the file open; the next purge retries.
        guard code == SQLITE_OK || code == SQLITE_BUSY else {
            throw error(code, "wal_checkpoint")
        }
    }

    // MARK: Private

    private func prepare(_ sql: String, cache: Bool) throws -> OpaquePointer {
        if cache, let cached = statementCache[sql] {
            return cached
        }
        var statement: OpaquePointer?
        let flags: UInt32 = cache ? UInt32(SQLITE_PREPARE_PERSISTENT) : 0
        let code = sqlite3_prepare_v3(handle, sql, -1, flags, &statement, nil)
        guard code == SQLITE_OK, let statement else {
            sqlite3_finalize(statement)
            throw error(code == SQLITE_OK ? SQLITE_MISUSE : code, "prepare", sql: sql)
        }
        if cache {
            statementCache[sql] = statement
        }
        return statement
    }
}

/// A prepared statement borrowed from `SQLiteConnection.withStatement`.
struct SQLiteStatement {
    let handle: OpaquePointer
    let connection: SQLiteConnection
    let sql: String

    /// Advances to the next row. Returns `false` when the statement is done.
    func step() throws -> Bool {
        let code = sqlite3_step(handle)
        switch code {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw connection.error(code, "step", sql: sql)
        }
    }

    var row: SQLiteRow {
        SQLiteRow(statement: handle)
    }
}
