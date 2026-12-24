import Foundation
import TrackerCore

// MARK: - Settings and small key/values

extension TrackerDatabase {
    /// Keys of the `settings` table.
    public enum SettingsKey {
        /// `TrackerSettings` as JSON. Reserved: not writable through ``TrackerDatabase/setValue(_:forKey:)``.
        public static let settings = "settings"
        /// Unix seconds of the last successful backup (written by ``TrackerDatabase/backup(to:keep:now:)``).
        public static let lastBackupAt = "lastBackupAt"
        /// Unix seconds of the last detail purge (written by ``TrackerDatabase/purgeExpiredDetails(now:retention:)``).
        public static let lastPurgeAt = "lastPurgeAt"
    }

    /// The stored settings merged over the current defaults (``TrackerSettings/decodeMerged(from:)``);
    /// the defaults if nothing is stored yet.
    public func loadSettings() throws -> TrackerSettings {
        let data = try sync { connection in
            try connection.queryFirst(SettingsSQL.select, [SettingsKey.settings]) { $0.data(0) }
        }
        guard let data, !data.isEmpty else { return TrackerSettings() }
        return TrackerSettings.decodeMerged(from: data)
    }

    /// Stores the settings as JSON.
    public func saveSettings(_ settings: TrackerSettings) throws {
        let data: Data
        do {
            data = try settings.encoded()
        } catch {
            throw TrackerDatabaseError(kind: .encoding, message: "settings could not be encoded")
        }
        try sync { connection in
            try connection.run(SettingsSQL.upsert, [SettingsKey.settings, data])
        }
    }

    /// A small stored string value, or `nil`.
    public func value(forKey key: String) throws -> String? {
        try sync { connection in
            try connection.queryFirst(SettingsSQL.select, [key]) { $0.string(0) }
        }
    }

    /// Stores a small string value; `nil` removes it. The key "settings" is reserved for ``saveSettings(_:)``.
    public func setValue(_ value: String?, forKey key: String) throws {
        guard key != SettingsKey.settings else {
            throw TrackerDatabaseError.invalidArgument("use saveSettings(_:) for the settings key")
        }
        try sync { connection in try writeValue(connection, value, forKey: key) }
    }

    /// A stored date (unix seconds), or `nil`.
    public func date(forKey key: String) throws -> Date? {
        try value(forKey: key).flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
    }

    /// Stores a date as unix seconds; `nil` removes it.
    public func setDate(_ date: Date?, forKey key: String) throws {
        try setValue(date.map { String($0.timeIntervalSince1970) }, forKey: key)
    }

    // MARK: - Internal

    /// Must be called with the lock held.
    func writeValue(_ connection: SQLiteConnection, _ value: String?, forKey key: String) throws {
        if let value {
            try connection.run(SettingsSQL.upsert, [key, value])
        } else {
            try connection.run(SettingsSQL.delete, [key])
        }
    }
}

enum SettingsSQL {
    static let select = "SELECT value FROM settings WHERE key = ?"
    static let upsert = """
        INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value
        """
    static let delete = "DELETE FROM settings WHERE key = ?"
}
