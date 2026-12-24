import Foundation
import SQLite3
import Testing
import TrackerCore
@testable import TrackerStorage

@Suite("File permissions")
struct FilePermissionTests {
    @Test("Directory 0700, database and WAL files 0600")
    func permissionsOnOpen() throws {
        let root = try TemporaryDirectory()
        let directory = root.url.appending(path: "PrivacyTimeTracker", directoryHint: .isDirectory)
        let url = directory.appending(path: "tracker.sqlite", directoryHint: .notDirectory)
        let db = try TrackerDatabase(url: url)
        _ = try db.insertSegment(Fixture.segment(from: 0, to: 10))

        #expect(try permissions(of: directory) == 0o700)
        #expect(try permissions(of: url) == 0o600)
        let wal = URL(filePath: url.path(percentEncoded: false) + "-wal")
        let shm = URL(filePath: url.path(percentEncoded: false) + "-shm")
        #expect(FileManager.default.fileExists(atPath: wal.path(percentEncoded: false)))
        #expect(try permissions(of: wal) == 0o600)
        #expect(try permissions(of: shm) == 0o600)

        // Reopening re-applies the modes.
        try FileProtection.setMode(0o644, atPath: url.path(percentEncoded: false))
        _ = try TrackerDatabase(url: url)
        #expect(try permissions(of: url) == 0o600)
    }

    @Test("Missing intermediate directories are created owner-only too")
    func intermediateDirectories() throws {
        let root = try TemporaryDirectory()
        let outer = root.url.appending(path: ".PrivacyTimeTracker.nosync", directoryHint: .isDirectory)
        let inner = outer.appending(path: "backups", directoryHint: .isDirectory)
        let db = try TrackerDatabase.inMemory()
        let backup = try db.backup(to: inner, keep: 1, now: Fixture.t0)
        #expect(try permissions(of: outer) == 0o700)
        #expect(try permissions(of: inner) == 0o700)
        #expect(try permissions(of: backup) == 0o600)

        let nested = root.url.appending(path: "a/b/tracker.sqlite", directoryHint: .notDirectory)
        _ = try TrackerDatabase(url: nested)
        #expect(try permissions(of: root.url.appending(path: "a", directoryHint: .isDirectory)) == 0o700)
        #expect(try permissions(of: root.url.appending(path: "a/b", directoryHint: .isDirectory)) == 0o700)
    }
}

@Suite("Backup")
struct BackupTests {
    /// Opens a backup read-only with the raw C API (no WAL files are created next to it).
    static func count(_ table: String, in url: URL) throws -> Int {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path(percentEncoded: false), &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            throw TrackerDatabaseError(kind: .sqlite, message: "open backup")
        }
        defer { sqlite3_close(handle) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM \(table)", -1, &statement, nil) == SQLITE_OK else {
            throw TrackerDatabaseError(kind: .sqlite, message: "prepare")
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw TrackerDatabaseError(kind: .sqlite, message: "step") }
        return Int(sqlite3_column_int64(statement, 0))
    }

    static func topicCount(_ topic: String, in url: URL) throws -> Int {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path(percentEncoded: false), &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw TrackerDatabaseError(kind: .sqlite, message: "open")
        }
        defer { sqlite3_close(handle) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM segments WHERE topic = ?", -1, &statement, nil) == SQLITE_OK else {
            throw TrackerDatabaseError(kind: .sqlite, message: "prepare")
        }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, topic, -1, transient)
        guard sqlite3_step(statement) == SQLITE_ROW else { throw TrackerDatabaseError(kind: .sqlite, message: "step") }
        return Int(sqlite3_column_int64(statement, 0))
    }

    static func fill(_ db: TrackerDatabase, marker: String) throws {
        _ = try db.insertSegment(Fixture.segment(
            from: 0, to: 60, domain: "\(marker).example",
            classification: Fixture.classification(project: "Client Portal", organization: "Agency", topic: "Topic \(marker)"),
            detail: Fixture.detail(title: "Titel \(marker)", url: "https://\(marker).example/path", path: "/Users/me/\(marker)/doc.docx")
        ))
        _ = try db.insertSegment(Fixture.segment(from: 60, to: 120))
        _ = try db.insertPresence(PresenceInterval(kind: .locked, start: Fixture.at(120), end: Fixture.at(900)))
        _ = try db.insertRule(ClassificationRule(matcher: .domain("youtube.com"), categoryID: "entertainment", origin: .learned, createdAt: Fixture.t0))
        var settings = TrackerSettings()
        settings.backupKeepCount = 5
        try db.saveSettings(settings)
        let key = TrackerDatabase.cacheKey(for: ContextKey(bundleID: "x", domain: nil, projectHint: nil, browserProfile: nil, title: marker))
        try db.cacheClassification(Fixture.classification(topic: "Cache \(marker)"), forKey: key)
    }

    @Test("Backup keeps long-term data but contains no details or cache entries")
    func excludesDetails() throws {
        let root = try TemporaryDirectory()
        // Letters only: the permanent topic "Thema <marker>" is sanitized, and digit runs would be stripped.
        let marker = "PRIVAT" + String((0..<8).map { _ in "ABCDEFGHJKLMNPQRSTUVWXYZ".randomElement()! })
        let db = try TrackerDatabase(url: root.file("tracker.sqlite"))
        try Self.fill(db, marker: marker)
        try db.checkpoint()
        #expect(try fileContains(root.file("tracker.sqlite"), "Titel \(marker)"))

        let backupDirectory = root.url.appending(path: "backups", directoryHint: .isDirectory)
        let now = Fixture.at(3_600)
        let url = try db.backup(to: backupDirectory, keep: 14, now: now)

        #expect(url.lastPathComponent == TrackerDatabase.backupFileName(for: now))
        #expect(try Self.count("segments", in: url) == 2)
        #expect(try Self.count("presence", in: url) == 1)
        #expect(try Self.count("projects", in: url) == 1 + Area.defaults(createdAt: Fixture.t0).count)
        #expect(try Self.count("rules", in: url) == 1)
        #expect(try Self.count("settings", in: url) == 1)
        #expect(try Self.count("segment_details", in: url) == 0)
        #expect(try Self.count("llm_cache", in: url) == 0)

        // Neither title, URL, path nor topic appear anywhere in the file; the domain (long-term) does.
        #expect(try !fileContains(url, "Titel \(marker)"))
        #expect(try !fileContains(url, "https://\(marker)"))
        #expect(try !fileContains(url, "/Users/me/\(marker)"))
        // The short sanitized topic is long-term data since v2 (docs/04-privacy.md) and stays in backups.
        #expect(try Self.topicCount("Topic \(marker)", in: url) == 1)
        #expect(try !fileContains(url, "Cache \(marker)"))
        #expect(try fileContains(url, "\(marker).example"))

        // Only the backup is left in the directory; it is owner-only.
        let names = try FileManager.default.contentsOfDirectory(atPath: backupDirectory.path(percentEncoded: false))
        #expect(names == [url.lastPathComponent])
        #expect(try permissions(of: url) == 0o600)
        #expect(try permissions(of: backupDirectory) == 0o700)
        #expect(try db.date(forKey: TrackerDatabase.SettingsKey.lastBackupAt) == now)

        // The working database still has its details.
        #expect(try db.rowCount("segment_details") == 1)
        #expect(try db.rowCount("llm_cache") == 1)

        // The backup opens as a normal tracker database.
        let restored = try TrackerDatabase(url: url)
        #expect(try restored.segments(from: Fixture.at(0), to: Fixture.at(120)).map(\.classification.projectName) == ["Client Portal", nil])
        #expect(try restored.loadSettings().backupKeepCount == 5)
    }

    @Test("Same day overwrites, older backups are rotated to `keep`")
    func rotation() throws {
        let root = try TemporaryDirectory()
        let directory = root.url.appending(path: "backups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let unrelated = directory.appending(path: "notes.txt", directoryHint: .notDirectory)
        try Data("keep me".utf8).write(to: unrelated)
        let stale = directory.appending(path: TrackerDatabase.temporaryPrefix + "crashed.tmp", directoryHint: .notDirectory)
        try Data("old".utf8).write(to: stale)

        let db = try TrackerDatabase.inMemory()
        _ = try db.insertSegment(Fixture.segment(from: 0, to: 60))
        let day: TimeInterval = 86_400
        var created: [URL] = []
        for index in 0..<5 {
            created.append(try db.backup(to: directory, keep: 3, now: Fixture.at(Double(index) * day)))
        }
        // Second backup on the last day replaces the first one of that day.
        _ = try db.insertSegment(Fixture.segment(from: 60, to: 120))
        let sameDay = try db.backup(to: directory, keep: 3, now: Fixture.at(4 * day + 60))
        #expect(sameDay == created[4])
        #expect(try Self.count("segments", in: sameDay) == 2)

        let remaining = TrackerDatabase.backups(in: directory)
        #expect(remaining.map(\.lastPathComponent) == created.suffix(3).reversed().map(\.lastPathComponent))
        #expect(FileManager.default.fileExists(atPath: unrelated.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: stale.path(percentEncoded: false)))
        #expect(try permissions(of: directory) == 0o700)

        // keep < 1 still keeps the newest backup.
        _ = try db.backup(to: directory, keep: 0, now: Fixture.at(5 * day))
        #expect(TrackerDatabase.backups(in: directory).count == 1)

        #expect(try TrackerDatabase.deleteBackups(in: directory) == 1)
        #expect(TrackerDatabase.backups(in: directory).isEmpty)
        #expect(FileManager.default.fileExists(atPath: unrelated.path(percentEncoded: false)))
    }

    @Test("Deleting all data removes every backup and lastBackupAt")
    func deleteAllDataAndBackups() throws {
        let root = try TemporaryDirectory()
        let directory = root.url.appending(path: "backups", directoryHint: .isDirectory)
        let db = try TrackerDatabase(url: root.file("tracker.sqlite"))
        try Self.fill(db, marker: "DEL")
        _ = try db.backup(to: directory, keep: 14, now: Fixture.at(0))
        _ = try db.backup(to: directory, keep: 14, now: Fixture.at(86_400))
        #expect(TrackerDatabase.backups(in: directory).count == 2)

        #expect(try db.deleteAllDataAndBackups(in: directory) == 2)
        #expect(TrackerDatabase.backups(in: directory).isEmpty)
        #expect(try db.rowCount("segments") == 0)
        #expect(try db.rowCount("segment_details") == 0)
        #expect(try db.date(forKey: TrackerDatabase.SettingsKey.lastBackupAt) == nil)
        #expect(try db.loadSettings().backupKeepCount == 5)
    }

    /// Flag shared with the background thread of the race test.
    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.withLock { value = true } }
        var isSet: Bool { lock.withLock { value } }
    }

    @Test("Deleting all data waits for a running backup and deletes it too")
    func deleteWaitsForRunningBackup() throws {
        let root = try TemporaryDirectory()
        let directory = root.url.appending(path: "backups", directoryHint: .isDirectory)
        let db = try TrackerDatabase(url: root.file("tracker.sqlite"))
        try Self.fill(db, marker: "RACE")

        // Simulate a backup in progress: it holds the backup lock.
        db.backupLock.lock()
        let finished = Flag()
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            _ = try? db.deleteAllDataAndBackups(in: directory)
            finished.set()
            done.signal()
        }
        Thread.sleep(forTimeInterval: 0.2)
        #expect(!finished.isSet, "the delete must wait for the backup")
        #expect(try db.rowCount("segments") == 2)
        // The "running" backup completes: its file lands in the directory before the lock is released.
        try FileProtection.prepareDirectory(directory, enforceIfExists: true)
        try Data("snapshot with pre-delete data".utf8).write(to: directory.appending(path: TrackerDatabase.backupFileName(for: Fixture.t0)))
        db.backupLock.unlock()

        #expect(done.wait(timeout: .now() + 10) == .success)
        #expect(finished.isSet)
        #expect(TrackerDatabase.backups(in: directory).isEmpty)
        #expect(try db.rowCount("segments") == 0)
    }

    @Test("The unscrubbed snapshot is staged next to the live database, never in the backup folder")
    func stagingOutsideBackupFolder() throws {
        let root = try TemporaryDirectory()
        let live = root.url.appending(path: "Application Support/PrivacyTimeTracker", directoryHint: .isDirectory)
        let backups = root.url.appending(path: "Documents/backups", directoryHint: .isDirectory)
        let db = try TrackerDatabase(url: live.appending(path: "tracker.sqlite", directoryHint: .notDirectory))
        try Self.fill(db, marker: "STAGE")

        #expect(db.backupStagingDirectory(fallback: backups).standardizedFileURL == live.standardizedFileURL)
        let memory = try TrackerDatabase.inMemory()
        #expect(memory.backupStagingDirectory(fallback: backups) == backups)

        // Leftovers of interrupted backups (old ones in the backup folder, new ones next to the database).
        let staleLive = live.appending(path: TrackerDatabase.temporaryPrefix + "crash.tmp", directoryHint: .notDirectory)
        let staleBackup = backups.appending(path: TrackerDatabase.temporaryPrefix + "old.tmp", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        try Data("Titel STAGE".utf8).write(to: staleLive)
        try Data("Titel STAGE".utf8).write(to: staleBackup)

        let url = try db.backup(to: backups, keep: 3, now: Fixture.t0)
        #expect(!FileManager.default.fileExists(atPath: staleLive.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: staleBackup.path(percentEncoded: false)))
        #expect(try FileManager.default.contentsOfDirectory(atPath: backups.path(percentEncoded: false)) == [url.lastPathComponent])
        let liveNames = try FileManager.default.contentsOfDirectory(atPath: live.path(percentEncoded: false))
        #expect(!liveNames.contains { $0.hasPrefix(TrackerDatabase.temporaryPrefix) }, "\(liveNames)")
        #expect(try Self.count("segment_details", in: url) == 0)
        #expect(try !fileContains(url, "Titel STAGE"))
    }

    @Test("Leftovers are removed without a backup, by deleteBackups and by deleting all data")
    func leftoverCleanup() throws {
        let root = try TemporaryDirectory()
        let live = root.url.appending(path: "live", directoryHint: .isDirectory)
        let backups = root.url.appending(path: "backups", directoryHint: .isDirectory)
        let db = try TrackerDatabase(url: live.appending(path: "tracker.sqlite", directoryHint: .notDirectory))
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        func plant() throws -> [URL] {
            let files = [
                live.appending(path: TrackerDatabase.temporaryPrefix + "1.tmp", directoryHint: .notDirectory),
                live.appending(path: TrackerDatabase.temporaryPrefix + "1.tmp-journal", directoryHint: .notDirectory),
                backups.appending(path: TrackerDatabase.temporaryPrefix + "2.tmp", directoryHint: .notDirectory),
            ]
            for file in files { try Data("x".utf8).write(to: file) }
            return files
        }
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

        // Without access to the backup folder (no backup made yet) only the live folder is cleaned.
        var files = try plant()
        db.removeBackupLeftovers(backupDirectory: nil)
        #expect(!exists(files[0]) && !exists(files[1]))
        #expect(exists(files[2]))
        db.removeBackupLeftovers(backupDirectory: backups)
        #expect(!exists(files[2]))

        files = try plant()
        _ = try TrackerDatabase.deleteBackups(in: backups)
        #expect(!exists(files[2]))

        files = try plant()
        _ = try db.deleteAllDataAndBackups(in: backups)
        #expect(files.allSatisfy { !exists($0) })
        // The live database itself is untouched.
        #expect(exists(live.appending(path: "tracker.sqlite", directoryHint: .notDirectory)))
    }

    @Test("Moving the scrubbed copy into place replaces the backup of the same day")
    func moveIntoPlace() throws {
        let root = try TemporaryDirectory()
        let source = root.file(TrackerDatabase.temporaryPrefix + "x.tmp")
        let destination = root.file("tracker-2026-10-20.sqlite")
        try Data("old".utf8).write(to: destination)
        try Data("new".utf8).write(to: source)
        try TrackerDatabase.moveScrubbedCopy(atPath: source.path(percentEncoded: false), to: destination, in: root.url)
        #expect(try Data(contentsOf: destination) == Data("new".utf8))
        #expect(!FileManager.default.fileExists(atPath: source.path(percentEncoded: false)))
    }

    @Test("Backup file names")
    func fileNames() {
        let utc = TimeZone(identifier: "UTC")!
        let berlin = TimeZone(identifier: "Europe/Berlin")!
        let lateEvening = Date(timeIntervalSince1970: 1_760_911_200) // 2025-10-19 22:00 UTC
        #expect(TrackerDatabase.backupFileName(for: lateEvening, timeZone: utc) == "tracker-2025-10-19.sqlite")
        #expect(TrackerDatabase.backupFileName(for: lateEvening, timeZone: berlin) == "tracker-2025-10-20.sqlite")

        #expect(TrackerDatabase.isBackupFileName("tracker-2026-10-19.sqlite"))
        #expect(!TrackerDatabase.isBackupFileName("tracker-2026-10-19.sqlite-wal"))
        #expect(!TrackerDatabase.isBackupFileName("tracker.sqlite"))
        #expect(!TrackerDatabase.isBackupFileName("tracker-2026_10_19.sqlite"))
        #expect(!TrackerDatabase.isBackupFileName("tracker-26-10-19.sqlite"))
        #expect(!TrackerDatabase.isBackupFileName(".tracker-backup-123.tmp"))
    }
}
