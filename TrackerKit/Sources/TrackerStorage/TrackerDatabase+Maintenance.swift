import Foundation
import TrackerCore

// MARK: - Retention and deletion

extension TrackerDatabase {
    /// Deletes details (titles, URLs, paths, topics) and LLM cache entries created before `now - retention`,
    /// then truncates the WAL so the deleted content does not linger there. Records `lastPurgeAt`.
    /// Returns the number of deleted rows (details + cache entries). Segments are kept.
    @discardableResult
    public func purgeExpiredDetails(now: Date = Date(), retention: TimeInterval) throws -> Int {
        let cutoff = now.addingTimeInterval(-max(0, retention))
        return try sync { connection in
            let deleted = try connection.transaction {
                let details = try connection.run(MaintenanceSQL.purgeDetails, [cutoff])
                let cached = try connection.run(MaintenanceSQL.purgeCache, [cutoff])
                try writeValue(connection, String(now.timeIntervalSince1970), forKey: SettingsKey.lastPurgeAt)
                return details + cached
            }
            try connection.checkpointTruncate()
            return deleted
        }
    }

    /// Deletes all recorded data – segments, details, presence, projects, rules, LLM cache – but keeps the
    /// settings table. Areas are reset to the four defaults: areas created from old organization names can
    /// carry client names, so they count as recorded data. Afterwards the file is vacuumed and the WAL truncated. Backups are not touched
    /// (see ``deleteBackups(in:)``).
    public func deleteAllData() throws {
        try sync { connection in
            try connection.transaction {
                for statement in MaintenanceSQL.deleteAll {
                    try connection.run(statement)
                }
                try SchemaV2.seedDefaultAreas(connection, now: Date())
                try SchemaV3.ensureCatchAlls(connection, now: Date())
            }
            resetSpans()
            try connection.execute("VACUUM")
            try connection.checkpointTruncate()
        }
    }

    // MARK: - Internal (tests, diagnostics)

    /// Current `PRAGMA journal_mode` ("wal" for file databases, "memory" in memory).
    func journalMode() throws -> String {
        try sync { try $0.journalMode() }
    }

    /// Forces a WAL checkpoint (TRUNCATE).
    func checkpoint() throws {
        try sync { try $0.checkpointTruncate() }
    }

    /// Number of rows in a table (tests only).
    func rowCount(_ table: String) throws -> Int {
        try sync { connection in
            try connection.queryFirst("SELECT COUNT(*) FROM \(table)") { $0.int(0) } ?? 0
        }
    }

    /// Names of all user tables (tests only).
    func tableNames() throws -> [String] {
        try sync { connection in
            try connection.query("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name") { $0.string(0) }
        }
    }
}

enum MaintenanceSQL {
    static let purgeDetails = "DELETE FROM segment_details WHERE created_at < ?"
    static let purgeCache = "DELETE FROM llm_cache WHERE created_at < ?"
    /// Children first, so `ON DELETE SET NULL` has nothing to update.
    static let deleteAll = [
        "DELETE FROM segment_details",
        "DELETE FROM segments",
        "DELETE FROM presence",
        "DELETE FROM projects",
        "DELETE FROM rules",
        "DELETE FROM llm_cache",
        "DELETE FROM areas",
    ]
}
