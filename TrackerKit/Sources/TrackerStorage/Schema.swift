import Foundation

/// Versioned schema. `PRAGMA user_version` holds the number of applied migrations.
///
/// Rules for future versions: only append to `migrations`, never edit an applied one. Migrations are additive:
/// columns and tables with user data are never dropped.
/// Dates are REAL unix seconds. Titles, URLs and paths live **only** in `segment_details` (24 h); since v2 the
/// short sanitized topic is kept permanently in `segments.topic`.
enum Schema {
    /// One schema step: plain SQL or Swift code (for backfills that need app logic).
    enum Migration: Sendable {
        case sql(String)
        case code(@Sendable (SQLiteConnection) throws -> Void)
    }

    static let migrations: [Migration] = [.sql(v1), .code(SchemaV2.migrate), .code(SchemaV3.migrate)]

    static var currentVersion: Int { migrations.count }

    /// Applies all missing migrations, each in its own transaction. Safe to call on every open.
    static func migrate(_ connection: SQLiteConnection) throws {
        let version = try connection.userVersion()
        guard version <= currentVersion else {
            throw TrackerDatabaseError(
                kind: .unsupportedSchemaVersion,
                message: "database schema version \(version) is newer than supported version \(currentVersion)"
            )
        }
        for index in version..<currentVersion {
            try connection.transaction {
                switch migrations[index] {
                case .sql(let sql): try connection.execute(sql)
                case .code(let body): try body(connection)
                }
                try connection.execute("PRAGMA user_version = \(index + 1)")
            }
        }
    }

    // MARK: - v1

    private static let v1 = """
        CREATE TABLE IF NOT EXISTS projects (
            id           INTEGER PRIMARY KEY,
            name         TEXT    NOT NULL UNIQUE COLLATE NOCASE,
            organization TEXT,
            keywords     TEXT    NOT NULL DEFAULT '[]',
            archived     INTEGER NOT NULL DEFAULT 0,
            created_at   REAL    NOT NULL
        );

        CREATE TABLE IF NOT EXISTS segments (
            id              INTEGER PRIMARY KEY,
            start           REAL    NOT NULL,
            "end"           REAL    NOT NULL,
            bundle_id       TEXT    NOT NULL,
            app_name        TEXT    NOT NULL,
            domain          TEXT,
            category_id     TEXT    NOT NULL,
            scope           TEXT    NOT NULL,
            project_id      INTEGER REFERENCES projects(id) ON DELETE SET NULL,
            organization    TEXT,
            activity_type   TEXT    NOT NULL,
            confidence      REAL    NOT NULL,
            source          TEXT    NOT NULL,
            needs_review    INTEGER NOT NULL DEFAULT 0,
            is_privacy_zone INTEGER NOT NULL DEFAULT 0,
            state_override  TEXT,
            reviewed        INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX IF NOT EXISTS segments_start ON segments(start);
        CREATE INDEX IF NOT EXISTS segments_needs_review ON segments(needs_review, reviewed, start);
        CREATE INDEX IF NOT EXISTS segments_project ON segments(project_id);

        CREATE TABLE IF NOT EXISTS segment_details (
            segment_id    INTEGER PRIMARY KEY REFERENCES segments(id) ON DELETE CASCADE,
            window_title  TEXT,
            url           TEXT,
            document_path TEXT,
            topic         TEXT,
            created_at    REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS segment_details_created_at ON segment_details(created_at);

        CREATE TABLE IF NOT EXISTS presence (
            id    INTEGER PRIMARY KEY,
            kind  TEXT NOT NULL,
            start REAL NOT NULL,
            "end" REAL NOT NULL,
            label TEXT
        );
        CREATE INDEX IF NOT EXISTS presence_start ON presence(start);

        CREATE TABLE IF NOT EXISTS rules (
            id            INTEGER PRIMARY KEY,
            matcher       TEXT    NOT NULL,
            and_matcher   TEXT,
            category_id   TEXT,
            scope         TEXT,
            project_name  TEXT,
            organization  TEXT,
            activity_type TEXT,
            needs_review  INTEGER,
            priority      INTEGER NOT NULL DEFAULT 0,
            origin        TEXT    NOT NULL,
            hit_count     INTEGER NOT NULL DEFAULT 0,
            created_at    REAL    NOT NULL
        );

        CREATE TABLE IF NOT EXISTS settings (
            key   TEXT PRIMARY KEY,
            value BLOB
        );

        CREATE TABLE IF NOT EXISTS llm_cache (
            key            TEXT PRIMARY KEY,
            classification TEXT NOT NULL,
            created_at     REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS llm_cache_created_at ON llm_cache(created_at);
        """
}
