import Foundation
import SQLite3
import Testing
import TrackerCore
@testable import TrackerStorage

@Suite("Schema and opening")
struct SchemaTests {
    @Test("In-memory database creates all tables at the current version")
    func createsSchema() throws {
        let db = try TrackerDatabase.inMemory()
        #expect(try db.schemaVersion() == TrackerDatabase.currentSchemaVersion)
        #expect(TrackerDatabase.currentSchemaVersion == 3)
        let tables = Set(try db.tableNames())
        for table in ["areas", "segments", "segment_details", "presence", "projects", "rules", "settings", "llm_cache"] {
            #expect(tables.contains(table), "missing table \(table)")
        }
        #expect(db.fileURL == nil)
    }

    @Test("File database uses WAL and keeps data across reopen (migration is idempotent)")
    func reopen() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("tracker.sqlite")
        do {
            let db = try TrackerDatabase(url: url)
            #expect(try db.journalMode() == "wal")
            try db.insertSegment(Fixture.segment(from: 0, to: 60, classification: Fixture.classification(project: "Client Portal")))
            try db.setValue("x", forKey: "marker")
        }
        for _ in 0..<2 {
            let db = try TrackerDatabase(url: url)
            #expect(try db.schemaVersion() == 3)
            #expect(try db.segments(from: Fixture.at(0), to: Fixture.at(60)).count == 1)
            #expect(try db.projects().filter { !$0.isCatchAll }.map(\.name) == ["Client Portal"])
            #expect(try db.value(forKey: "marker") == "x")
        }
    }

    @Test("A database from a newer app version is refused")
    func refusesNewerSchema() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("tracker.sqlite")
        do {
            var handle: OpaquePointer?
            #expect(sqlite3_open(url.path(percentEncoded: false), &handle) == SQLITE_OK)
            #expect(sqlite3_exec(handle, "PRAGMA user_version = 99", nil, nil, nil) == SQLITE_OK)
            sqlite3_close(handle)
        }
        #expect {
            _ = try TrackerDatabase(url: url)
        } throws: { error in
            (error as? TrackerDatabaseError)?.kind == .unsupportedSchemaVersion
        }
    }

    @Test("Default locations")
    func defaultLocations() {
        let db = TrackerDatabase.defaultURL().path(percentEncoded: false)
        #expect(db.hasSuffix("/Library/Application Support/PrivacyTimeTracker/tracker.sqlite"))
        let backups = TrackerDatabase.defaultBackupDirectory().path(percentEncoded: false)
        #expect(backups.hasSuffix("/Documents/.PrivacyTimeTracker.nosync/backups") || backups.hasSuffix("/Documents/.PrivacyTimeTracker.nosync/backups/"))
    }

    @Test("Errors carry the SQLite message")
    func errorMessage() throws {
        let db = try TrackerDatabase.inMemory()
        let first = try db.insertRule(ClassificationRule(matcher: .domain("youtube.com"), origin: .user, createdAt: Fixture.t0))
        #expect(first > 0)
        #expect {
            try db.sync { connection in
                try connection.run("INSERT INTO projects (id, name, created_at) VALUES (1, 'A', 0)")
                try connection.run("INSERT INTO projects (id, name, created_at) VALUES (2, 'a', 0)")
            }
        } throws: { error in
            guard let error = error as? TrackerDatabaseError else { return false }
            return error.kind == .sqlite && error.message.contains("UNIQUE")
        }
    }
}
