import Foundation
import Testing
import TrackerCore
@testable import TrackerStorage

/// Databases created while the app was German keep their stored names; the app must go on recognizing them.
@Suite("Names from the German version")
struct LegacyNameTests {
    @Test("A stored catch-all “Sonstiges” is adopted and shown as “Other”")
    func catchAll() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("tracker.sqlite")
        try MigrationV2Tests.makeV1Database(at: url)
        do {
            let raw = try SQLiteConnection(path: url.path(percentEncoded: false))
            defer { raw.close() }
            try raw.execute("""
                UPDATE projects SET name = 'Sonstiges', organization = 'Agency' WHERE name = 'Other';
                INSERT INTO projects (id, name, organization, keywords, archived, created_at)
                    VALUES (9, 'Sonstiges Products', 'Products', '[]', 0, 0);
                """)
        }
        let db = try TrackerDatabase(url: url)
        let catchAlls = try db.projects().filter(\.isCatchAll)
        #expect(catchAlls.contains { $0.name == "Sonstiges" && $0.id == 4 })
        #expect(catchAlls.contains { $0.name == "Sonstiges Products" && $0.id == 9 })
        #expect(catchAlls.allSatisfy { $0.displayName == "Other" })
    }
}
