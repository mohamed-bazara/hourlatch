import Foundation
import TrackerCore

// MARK: - Daily backup without details (docs/09-implementation-plan.md, section 1.2)

extension TrackerDatabase {
    /// Writes a consistent copy of the long-term data to `directory/tracker-YYYY-MM-DD.sqlite` and returns its URL.
    ///
    /// 1. `VACUUM INTO` a temporary file in ``backupStagingDirectory(fallback:)`` – next to the live database,
    ///    not in `directory` (which is in "Dokumente" and therefore in Time Machine), so the unscrubbed snapshot
    ///    never lands in a folder that is backed up.
    /// 2. In that copy, all `segment_details` and `llm_cache` rows are deleted and the file is vacuumed,
    ///    so the backup contains **no** titles, URLs, paths or topics.
    /// 3. The scrubbed copy gets mode 0600 (directory 0700) and is atomically moved into `directory`;
    ///    a backup of the same day is replaced.
    /// 4. Only the newest `keep` backups (at least 1) remain. `lastBackupAt` is recorded.
    @discardableResult
    public func backup(to directory: URL = TrackerDatabase.defaultBackupDirectory(), keep: Int, now: Date = Date()) throws -> URL {
        try backupLock.withLock {
            try FileProtection.prepareDirectory(directory, enforceIfExists: true)
            let staging = backupStagingDirectory(fallback: directory)
            Self.removeStaleTemporaryFiles(in: staging)
            Self.removeStaleTemporaryFiles(in: directory)

            let snapshotPath = Self.temporaryFilePath(in: staging)
            defer { FileProtection.removeDatabaseFiles(atPath: snapshotPath) }

            try sync { connection in
                try connection.run("VACUUM INTO ?", [snapshotPath], cache: false)
            }
            try FileProtection.setMode(FileProtection.fileMode, atPath: snapshotPath)
            try Self.scrubBackupCopy(atPath: snapshotPath)
            try FileProtection.setMode(FileProtection.fileMode, atPath: snapshotPath)

            let destination = directory.appending(path: Self.backupFileName(for: now), directoryHint: .notDirectory)
            try Self.moveScrubbedCopy(atPath: snapshotPath, to: destination, in: directory)
            try Self.rotateBackups(in: directory, keep: keep)
            try sync { connection in
                try writeValue(connection, String(now.timeIntervalSince1970), forKey: SettingsKey.lastBackupAt)
            }
            return destination
        }
    }

    /// Backups in `directory`, newest first.
    public static func backups(in directory: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        return names
            .filter(isBackupFileName)
            .sorted(by: >)
            .map { directory.appending(path: $0, directoryHint: .notDirectory) }
    }

    /// Deletes all backups in `directory` (e.g. together with ``deleteAllData()``), and leftovers of an interrupted
    /// backup there. Returns how many backups were deleted.
    @discardableResult
    public static func deleteBackups(in directory: URL) throws -> Int {
        removeStaleTemporaryFiles(in: directory)
        let all = backups(in: directory)
        for url in all {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                throw TrackerDatabaseError.fileSystem("delete backup", underlying: error)
            }
        }
        return all.count
    }

    /// Deletes all recorded data (``deleteAllData()``) and every backup in `directory` as one step, and clears
    /// `lastBackupAt`. Holds the backup lock throughout: a backup that is running finishes first and is then
    /// deleted, so no snapshot taken before the deletion can be renamed into place afterwards.
    /// Returns the number of deleted backups.
    @discardableResult
    public func deleteAllDataAndBackups(in directory: URL) throws -> Int {
        try backupLock.withLock {
            try deleteAllData()
            Self.removeStaleTemporaryFiles(in: backupStagingDirectory(fallback: directory))
            let deleted = try Self.deleteBackups(in: directory)
            try sync { connection in
                try writeValue(connection, nil, forKey: SettingsKey.lastBackupAt)
            }
            return deleted
        }
    }

    /// Removes leftovers of an interrupted backup (crash or power loss during the snapshot): always next to the
    /// live database, and in `backupDirectory` when given. Call it at launch, whether backups are enabled or not.
    /// Waits for a backup that is running.
    public func removeBackupLeftovers(backupDirectory: URL?) {
        backupLock.withLock {
            if let staging = liveDatabaseDirectory {
                Self.removeStaleTemporaryFiles(in: staging)
            }
            if let backupDirectory {
                Self.removeStaleTemporaryFiles(in: backupDirectory)
            }
        }
    }

    // MARK: - Internal

    static let temporaryPrefix = ".tracker-backup-"

    /// Where the unscrubbed snapshot of a backup is written: the folder of the live database (owner-only, outside
    /// the backup folder). An in-memory database has none and uses `fallback`.
    func backupStagingDirectory(fallback: URL) -> URL {
        liveDatabaseDirectory ?? fallback
    }

    /// Folder of the database file (`nil` in memory).
    var liveDatabaseDirectory: URL? {
        fileURL?.deletingLastPathComponent()
    }

    static func temporaryFilePath(in directory: URL) -> String {
        directory
            .appending(path: temporaryPrefix + UUID().uuidString + ".tmp", directoryHint: .notDirectory)
            .path(percentEncoded: false)
    }

    /// Moves the scrubbed snapshot to `destination` in `directory`: an atomic rename on the same volume; across
    /// volumes the (scrubbed) file is first copied to a temporary file in `directory` and then renamed, so a
    /// backup never appears half-written.
    static func moveScrubbedCopy(atPath source: String, to destination: URL, in directory: URL) throws {
        let destinationPath = destination.path(percentEncoded: false)
        if rename(source, destinationPath) == 0 { return }
        let code = errno
        guard code == EXDEV else { throw TrackerDatabaseError.fileSystem("rename backup", code: code) }

        let temporaryPath = temporaryFilePath(in: directory)
        defer { unlink(temporaryPath) }
        do {
            try FileManager.default.copyItem(atPath: source, toPath: temporaryPath)
        } catch {
            throw TrackerDatabaseError.fileSystem("copy backup", underlying: error)
        }
        try FileProtection.setMode(FileProtection.fileMode, atPath: temporaryPath)
        guard rename(temporaryPath, destinationPath) == 0 else {
            throw TrackerDatabaseError.fileSystem("rename backup", code: errno)
        }
    }

    /// `tracker-YYYY-MM-DD.sqlite` in the Gregorian calendar and the current time zone.
    static func backupFileName(for date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let year = parts.year ?? 0
        let month = parts.month ?? 0
        let day = parts.day ?? 0
        return "tracker-" + pad(year, 4) + "-" + pad(month, 2) + "-" + pad(day, 2) + ".sqlite"
    }

    /// Matches `tracker-NNNN-NN-NN.sqlite` exactly.
    static func isBackupFileName(_ name: String) -> Bool {
        let prefix = "tracker-"
        let suffix = ".sqlite"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return false }
        let datePart = Array(name.dropFirst(prefix.count).dropLast(suffix.count).utf8)
        guard datePart.count == 10 else { return false }
        for (index, byte) in datePart.enumerated() {
            let isDash = byte == UInt8(ascii: "-")
            let isDigit = (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
            let valid = (index == 4 || index == 7) ? isDash : isDigit
            if !valid {
                return false
            }
        }
        return true
    }

    /// Removes everything except long-term data from the snapshot. Uses no on-disk journal, so the deleted
    /// content is not copied anywhere; `VACUUM` rewrites the file without the freed pages.
    static func scrubBackupCopy(atPath path: String) throws {
        let copy = try SQLiteConnection(path: path)
        defer { copy.close() }
        try copy.execute("""
            PRAGMA journal_mode = OFF;
            PRAGMA secure_delete = ON;
            DELETE FROM segment_details;
            DELETE FROM llm_cache;
            VACUUM;
            """)
        let remaining = try copy.queryFirst(
            "SELECT (SELECT COUNT(*) FROM segment_details) + (SELECT COUNT(*) FROM llm_cache)"
        ) { $0.int(0) }
        guard remaining == 0 else {
            throw TrackerDatabaseError(kind: .sqlite, message: "backup copy still contains details")
        }
    }

    static func rotateBackups(in directory: URL, keep: Int) throws {
        for url in backups(in: directory).dropFirst(max(1, keep)) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                throw TrackerDatabaseError.fileSystem("rotate backups", underlying: error)
            }
        }
    }

    /// Leftovers of an interrupted backup (they may still contain details).
    static func removeStaleTemporaryFiles(in directory: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        for name in names where name.hasPrefix(temporaryPrefix) {
            unlink(directory.appending(path: name, directoryHint: .notDirectory).path(percentEncoded: false))
        }
    }

    private static func pad(_ value: Int, _ width: Int) -> String {
        let digits = String(value)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
}
