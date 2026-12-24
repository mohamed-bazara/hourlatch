import Foundation
import TrackerCore

/// Local SQLite store of the tracker (docs/09-implementation-plan.md, sections 1.2 and 1.3).
///
/// - One connection, guarded by a lock: every public method is synchronous and thread-safe.
/// - Long-term data (areas, segments incl. their short sanitized AI topic, presence, projects, rules, settings) is
///   kept forever.
/// - Raw details (window title, URL, document path, 24 h topic) live only in `segment_details` and are removed by
///   ``purgeExpiredDetails(now:retention:)``. They are never part of a backup.
/// - Files are owner-only (directory 0700, database and WAL files 0600); `secure_delete` overwrites deleted content.
public final class TrackerDatabase: @unchecked Sendable {
    /// Schema version written by this build (`PRAGMA user_version`).
    public static let currentSchemaVersion = Schema.currentVersion

    /// Location of the database file, `nil` for an in-memory database.
    public let fileURL: URL?

    private let connection: SQLiteConnection
    private let lock = NSLock()
    /// Serializes whole backups (snapshot + scrub + rotation).
    let backupLock = NSLock()
    /// Longest `end - start` per table, used to bound range queries on the `start` index. Guarded by `lock`.
    private var maxSpans: [SpanTable: Double] = [:]

    // MARK: - Opening

    /// Opens or creates the database at `url`.
    ///
    /// Creates a missing parent directory with mode 0700, the database file with 0600, and sets 0600 on the
    /// `-wal` / `-shm` files after opening. Applies pending schema migrations.
    public convenience init(url: URL) throws {
        let path = url.path(percentEncoded: false)
        try FileProtection.prepareDirectory(url.deletingLastPathComponent(), enforceIfExists: false)
        try FileProtection.createPrivateFileIfMissing(atPath: path)
        try self.init(connection: SQLiteConnection(path: path), fileURL: url)
    }

    /// A private, empty in-memory database (for tests and previews).
    public static func inMemory() throws -> TrackerDatabase {
        try TrackerDatabase(connection: SQLiteConnection(path: ":memory:"), fileURL: nil)
    }

    private init(connection: SQLiteConnection, fileURL: URL?) throws {
        self.connection = connection
        self.fileURL = fileURL
        try connection.execute("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            PRAGMA foreign_keys = ON;
            PRAGMA secure_delete = ON;
            PRAGMA busy_timeout = 3000;
            PRAGMA temp_store = MEMORY;
            """)
        try Schema.migrate(connection)
        if let fileURL {
            try FileProtection.protectDatabaseFiles(atPath: fileURL.path(percentEncoded: false))
        }
    }

    // MARK: - Default locations

    /// `~/Library/Application Support/PrivacyTimeTracker/tracker.sqlite`
    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        return base
            .appending(path: "PrivacyTimeTracker", directoryHint: .isDirectory)
            .appending(path: "tracker.sqlite", directoryHint: .notDirectory)
    }

    /// `~/Documents/.PrivacyTimeTracker.nosync/backups` – hidden, excluded from iCloud Drive by the `.nosync`
    /// suffix, included in Time Machine.
    public static func defaultBackupDirectory() -> URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Documents", directoryHint: .isDirectory)
        return documents
            .appending(path: ".PrivacyTimeTracker.nosync", directoryHint: .isDirectory)
            .appending(path: "backups", directoryHint: .isDirectory)
    }

    // MARK: - Diagnostics

    /// Schema version stored in the file (`PRAGMA user_version`).
    public func schemaVersion() throws -> Int {
        try sync { try $0.userVersion() }
    }

    // MARK: - Internal plumbing

    /// Runs `body` with exclusive access to the connection.
    @discardableResult
    func sync<T>(_ body: (SQLiteConnection) throws -> T) throws -> T {
        try lock.withLock { try body(connection) }
    }

    enum SpanTable: String {
        case segments
        case presence
    }

    /// Lower bound for `start` so that a range query can use the `start` index:
    /// a row overlapping `[from, …)` cannot start earlier than `from - longest row`.
    /// Must be called with the lock held (inside `sync`).
    func lowerStartBound(_ connection: SQLiteConnection, _ table: SpanTable, from: Date) throws -> Double {
        let span: Double
        if let cached = maxSpans[table] {
            span = cached
        } else {
            span = try connection.queryFirst("SELECT COALESCE(MAX(\"end\" - start), 0) FROM \(table.rawValue)") { $0.double(0) } ?? 0
            maxSpans[table] = span
        }
        // One second of slack against floating point rounding.
        return from.timeIntervalSince1970 - max(0, span) - 1
    }

    /// Records a row's span. Must be called with the lock held.
    func noteSpan(_ table: SpanTable, start: Date, end: Date) {
        let span = end.timeIntervalSince(start)
        if let cached = maxSpans[table], span > cached {
            maxSpans[table] = span
        }
    }

    /// Forgets cached spans (after bulk deletes). Must be called with the lock held.
    func resetSpans() {
        maxSpans.removeAll()
    }
}
