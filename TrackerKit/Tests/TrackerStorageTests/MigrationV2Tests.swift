import Foundation
import SQLite3
import Testing
import TrackerCore
@testable import TrackerStorage

@Suite("Migration v1 → v2")
struct MigrationV2Tests {
    /// Writes a v1-shaped database file with the raw C API.
    static func makeV1Database(at url: URL) throws {
        guard case .sql(let v1) = Schema.migrations[0] else { Issue.record("v1 is SQL"); return }
        var handle: OpaquePointer?
        guard sqlite3_open(url.path(percentEncoded: false), &handle) == SQLITE_OK else {
            throw TrackerDatabaseError(kind: .sqlite, message: "open")
        }
        defer { sqlite3_close(handle) }
        func exec(_ sql: String) throws {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
                throw TrackerDatabaseError(kind: .sqlite, message: String(cString: sqlite3_errmsg(handle)))
            }
        }
        try exec(v1)
        try exec("PRAGMA user_version = 1")
        try exec("""
            INSERT INTO projects (id, name, organization, keywords, archived, created_at) VALUES
                (1, 'Client Portal', 'Agency', '["portal"]', 0, 0),
                (2, 'Website', 'agency', '[]', 0, 0),
                (3, 'Relaunch', 'Client X', '[]', 0, 0),
                (4, 'Other', NULL, '[]', 0, 0);
            INSERT INTO rules (id, matcher, category_id, organization, origin, created_at) VALUES
                (1, '{"domain":{"_0":"client.example"}}', 'coding', 'Client X', 'user', 0),
                (2, '{"domain":{"_0":"youtube.com"}}', 'entertainment', NULL, 'learned', 0);
            INSERT INTO segments (id, start, "end", bundle_id, app_name, domain, category_id, scope, project_id,
                                  organization, activity_type, confidence, source) VALUES
                (1, 0, 60, 'com.microsoft.VSCode', 'Code', NULL, 'coding', 'work', 1, 'Agency', 'other', 0.9, 'builtInRule'),
                (2, 60, 120, 'com.apple.Safari', 'Safari', 'youtube.com', 'entertainment', 'personal', NULL, NULL, 'other', 0.8, 'builtInRule'),
                (3, 120, 180, 'com.apple.Safari', 'Safari', 'instagram.com', 'social', 'personal', NULL, 'Products', 'other', 0.8, 'builtInRule'),
                (4, 180, 240, 'com.openai.chat', 'ChatGPT', NULL, 'ai', 'work', NULL, 'Products', 'other', 0.5, 'llm'),
                (5, 240, 300, 'com.apple.Safari', 'Safari', 'wikipedia.org', 'research', 'work', 3, NULL, 'research', 0.4, 'fallback'),
                (6, 300, 360, 'com.apple.Safari', 'Safari', 'youtube.com', 'entertainment', 'work', 2, 'Agency', 'meeting', 1, 'manual'),
                (7, 360, 420, 'com.apple.finder', 'Finder', NULL, 'system', 'unknown', NULL, NULL, 'other', 0.6, 'builtInRule'),
                (8, 420, 480, 'com.apple.Safari', 'Safari', 'example.com', 'research', 'work', NULL, NULL, 'research', 0.4, 'llm'),
                (9, 480, 540, 'com.apple.Safari', 'Safari', 'example.com', 'research', 'work', NULL, NULL, 'research', 0.4, 'llm'),
                (10, 540, 600, 'com.apple.mail', 'Mail', NULL, 'communication', 'work', NULL, NULL, 'other', 0.4, 'llm'),
                (11, 600, 660, 'com.apple.Safari', 'Safari', 'example.com', 'research', 'work', NULL, NULL, 'research', 0.4, 'llm');
            INSERT INTO segment_details (segment_id, window_title, url, document_path, topic, created_at) VALUES
                (4, 'Chat – Proposal', NULL, NULL, 'Proposal: website relaunch for client with many details', 180),
                (5, 'solar storage – Wikipedia', 'https://de.wikipedia.org/wiki/solar storage', NULL, 'solar storage – Wikipedia', 240),
                (8, 'Example page', NULL, NULL, 'Example page', 420),
                (9, 'Referral Müller (3) – Safari', NULL, NULL, 'Referral Müller', 480),
                (10, '✳  (12) Proposal   Client Schmidt — Mail', NULL, NULL, 'Proposal Client Schm', 540),
                (11, 'Referral – Safari', NULL, NULL, 'Research zu Behandlungen', 600);
            """)
    }

    static func areaRows(_ db: TrackerDatabase) throws -> [String: Int64] {
        Dictionary(uniqueKeysWithValues: try db.areas(includeArchived: true).map { ($0.name, $0.id!) })
    }

    @Test("A v1 database is migrated: areas seeded and backfilled, activities mapped, only AI topics copied")
    func migratesV1() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("tracker.sqlite")
        try Self.makeV1Database(at: url)

        var snapshots: [[String]] = []
        for _ in 0..<2 {
            let db = try TrackerDatabase(url: url)
            #expect(try db.schemaVersion() == TrackerDatabase.currentSchemaVersion)
            let areas = try Self.areaRows(db)
            #expect(Set(areas.keys) == ["Agency", "Products", "Personal Hobbies", "Personal Media", "Client X"])
            let agency = try #require(areas["Agency"])
            let products = try #require(areas["Products"])
            let kundeX = try #require(areas["Client X"])
            let consumption = try #require(areas["Personal Media"])
            #expect(try db.area(id: kundeX)?.kind == .work)
            #expect(try db.area(id: consumption)?.productivity == .distracting)

            // Projects: organization → area (case-insensitive), unknown organization creates an area.
            #expect(try db.project(named: "Client Portal")?.areaID == agency)
            #expect(try db.project(named: "Client Portal")?.keywords == ["portal"])
            #expect(try db.project(named: "Website")?.areaID == agency)
            #expect(try db.project(named: "Relaunch")?.areaID == kundeX)
            #expect(try db.project(named: "Other")?.areaID == nil)
            #expect(try db.project(named: "Other")?.folders == [])

            // Rules: organization → area.
            let rules = try db.rules()
            #expect(rules.first { $0.id == 1 }?.areaID == kundeX)
            #expect(rules.first { $0.id == 2 }?.areaID == nil)

            let segments = Dictionary(uniqueKeysWithValues: try db.segments(from: Fixture.at(-1e10), to: Date.distantFuture)
                .map { ($0.id!, $0.classification) })
            #expect(segments.count == 11)
            // Area from project, else organization; entertainment/social → Personal Media.
            #expect(segments[1]?.areaID == agency)
            #expect(segments[1]?.activityType == .implementation)
            #expect(segments[2]?.areaID == consumption)
            #expect(segments[2]?.activityType == .consumption)
            #expect(segments[3]?.areaID == consumption)
            #expect(segments[3]?.activityType == .consumption)
            #expect(segments[4]?.areaID == products)
            #expect(segments[4]?.activityType == .implementation)
            #expect(segments[5]?.areaID == kundeX)
            #expect(segments[5]?.activityType == .research)
            // A manual assignment keeps its area and activity.
            #expect(segments[6]?.areaID == agency)
            #expect(segments[6]?.activityType == .meeting)
            #expect(segments[7]?.areaID == nil)
            #expect(segments[7]?.activityType == .admin)
            // Old columns stay readable.
            #expect(segments[3]?.categoryID == "social")
            #expect(segments[3]?.organization == "Products")

            // Only the AI topic is copied (sanitized, ≤ 5 words); title fallbacks are not.
            #expect(segments[4]?.topic == "Proposal: website relaunch for client…")
            #expect(segments[5]?.topic == nil)
            #expect(segments[8]?.topic == nil)
            // Normalized titles (app suffix, unread counter, markers, whitespace, truncation removed) are not copied.
            #expect(segments[9]?.topic == nil)
            #expect(segments[10]?.topic == nil)
            #expect(segments[11]?.topic == "Research zu Behandlungen")

            snapshots.append(try db.sync { connection in
                try connection.query("SELECT id || ':' || COALESCE(area_id, '-') || ':' || activity_type || ':' || COALESCE(topic, '-') FROM segments ORDER BY id") { $0.string(0) }
            })
            #expect(try db.rowCount("areas") == 5)
            // Four projects of v1 plus the catch-all of every area (v3).
            #expect(try db.rowCount("projects") == 4 + 5)
        }
        #expect(snapshots[0] == snapshots[1])
    }

    @Test("Running the v2 step again changes nothing")
    func idempotent() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("tracker.sqlite")
        try Self.makeV1Database(at: url)
        let db = try TrackerDatabase(url: url)
        let before = try Self.areaRows(db)
        try db.sync { connection in
            try connection.transaction { try SchemaV2.migrate(connection) }
        }
        #expect(try Self.areaRows(db) == before)
        #expect(try db.rowCount("segments") == 11)
    }

    @Test("Title-derived detail topics are recognized")
    func titleDerived() {
        #expect(SchemaV2.isTitleDerived("Referral Müller", windowTitle: "(3) Referral Müller – Safari"))
        #expect(SchemaV2.isTitleDerived("referral muller", windowTitle: "Referral Müller"))
        #expect(SchemaV2.isTitleDerived("Proposal Client Sch", windowTitle: "●  Proposal  Client Schmidt — Mail"))
        #expect(SchemaV2.isTitleDerived("", windowTitle: "Something"))
        #expect(!SchemaV2.isTitleDerived("Proposal for relaunch", windowTitle: "Chat – Proposal"))
        #expect(!SchemaV2.isTitleDerived("Referral Müller", windowTitle: nil))
    }

    @Test("A fresh database gets the four default areas")
    func freshDefaults() throws {
        let db = try TrackerDatabase.inMemory()
        let areas = try db.areas()
        #expect(areas.map(\.name) == ["Agency", "Products", "Personal Hobbies", "Personal Media"])
        #expect(areas.map(\.kind) == [.work, .work, .personal, .personal])
        #expect(areas.map(\.productivity) == [.productive, .productive, .neutral, .distracting])
    }
}
