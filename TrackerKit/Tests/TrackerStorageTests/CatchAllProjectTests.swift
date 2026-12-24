import Foundation
import Testing
import TrackerCore
@testable import TrackerStorage

/// Every area has one fixed project "Other" that collects its time without a specific project.
@Suite("Catch-all project \"Other\"")
struct CatchAllProjectTests {
    static func catchAll(_ db: TrackerDatabase, _ area: String) throws -> Project {
        let id = try #require(try db.area(named: area)?.id)
        let found = try db.projects(includeArchived: true).filter { $0.isCatchAll && $0.areaID == id }
        #expect(found.count == 1)
        return try #require(found.first)
    }

    static func classification(project: String? = nil, organization: String? = nil, area: Int64? = nil) -> Classification {
        var result = Fixture.classification(project: project, organization: organization)
        result.areaID = area
        return result
    }

    @Test("Fresh, new and reset areas have exactly one, all shown as \"Other\"")
    func everyArea() throws {
        let db = try TrackerDatabase.inMemory()
        _ = try db.insertArea(AreaTests.area("Musik"))
        for area in try db.areas(includeArchived: true) {
            #expect(try Self.catchAll(db, area.name).displayName == "Other")
        }
        #expect(try Self.catchAll(db, "Agency").name == "Other")
        #expect(try Self.catchAll(db, "Musik").name == "Other Musik")
        try db.deleteAllData()
        #expect(try db.projects().filter(\.isCatchAll).count == 4)
    }

    @Test("Time in an area without project, or with another area's catch-all, goes to the area's own")
    func newTime() throws {
        let db = try TrackerDatabase.inMemory()
        let agency = try Self.catchAll(db, "Agency"), products = try Self.catchAll(db, "Products")
        func stored(_ classification: Classification) throws -> Classification? {
            let id = try db.insertSegment(Fixture.segment(from: 0, to: 60, classification: classification))
            return try db.segment(id: id)?.classification
        }
        #expect(try stored(Self.classification(area: products.areaID))?.projectName == products.name)
        #expect(try stored(Self.classification(organization: "Agency"))?.projectName == "Other")
        #expect(try stored(Self.classification(project: "Other", area: products.areaID))?.projectName == products.name)
        // "Other" of an organization is the one of its area.
        let byOrganization = try stored(Self.classification(project: "Other", organization: "Products"))
        #expect(byOrganization?.projectName == products.name && byOrganization?.areaID == products.areaID)
        // A real project stays, unassigned time stays unassigned.
        #expect(try stored(Self.classification(project: "Website", area: agency.areaID))?.projectName == "Website")
        let unassigned = try stored(Self.classification())
        #expect(unassigned?.projectName == nil && unassigned?.areaID == nil)

        // Corrections take the same path.
        let id = try db.insertSegment(Fixture.segment(from: 60, to: 120, classification: Self.classification()))
        try db.applyReview(segmentIDs: [id], classification: Self.classification(area: products.areaID))
        #expect(try db.segment(id: id)?.classification.projectName == products.name)
    }

    @Test("It cannot be renamed, moved, archived or deleted; hints can change")
    func fixed() throws {
        let db = try TrackerDatabase.inMemory()
        let project = try Self.catchAll(db, "Agency")
        let products = try #require(try db.area(named: "Products")?.id)
        var renamed = project, moved = project, archived = project, hinted = project
        renamed.name = "Anderes"
        moved.areaID = products
        archived.isArchived = true
        hinted.keywords = ["büro"]
        #expect(throws: TrackerDatabaseError.self) { try db.updateProject(renamed) }
        #expect(throws: TrackerDatabaseError.self) { try db.updateProject(moved) }
        #expect(throws: TrackerDatabaseError.self) { try db.updateProject(archived) }
        #expect(throws: TrackerDatabaseError.self) { try db.moveProject(id: project.id!, toArea: products) }
        #expect(throws: TrackerDatabaseError.self) { try db.deleteProject(id: project.id!) }
        try db.updateProject(hinted)
        #expect(try Self.catchAll(db, "Agency") == hinted)
    }

    @Test("Deleting a project files its time under \"Other\"; deleting an area removes its \"Other\"")
    func deletions() throws {
        let db = try TrackerDatabase.inMemory()
        let agency = try Self.catchAll(db, "Agency")
        let project = try db.insertProject(Project(name: "Website", areaID: agency.areaID, createdAt: Fixture.t0))
        let id = try db.insertSegment(Fixture.segment(from: 0, to: 60, classification: Self.classification(project: "Website", area: agency.areaID)))
        try db.deleteProject(id: project.id!)
        #expect(try db.segment(id: id)?.classification.projectName == "Other")

        let music = try db.insertArea(AreaTests.area("Musik"))
        let rule = ClassificationRule(matcher: .domain("example.com"), projectName: "Other Musik", areaID: music.id, origin: .learned, createdAt: Fixture.t0)
        try db.insertRule(rule)
        try db.deleteArea(id: music.id!)
        #expect(try db.project(named: "Other Musik") == nil)
        #expect(try db.rules().first?.projectName == nil)
    }

    @Test("v2 → v3: existing catch-alls are adopted, missing ones created, only time without project moves")
    func migration() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("tracker.sqlite")
        try MigrationV2Tests.makeV1Database(at: url)
        do {
            let raw = try SQLiteConnection(path: url.path(percentEncoded: false))
            defer { raw.close() }
            try raw.transaction { try SchemaV2.migrate(raw) }
            try raw.execute("""
                UPDATE projects SET area_id = (SELECT id FROM areas WHERE name = 'Agency') WHERE name = 'Other';
                INSERT INTO projects (id, name, area_id, archived, created_at)
                    VALUES (5, 'sonstiges client x', (SELECT id FROM areas WHERE name = 'Client X'), 1, 0);
                PRAGMA user_version = 2;
                """)
        }
        let dump = "SELECT id || ':' || COALESCE(area_id, '-') || ':' || COALESCE(project_id, '-') || ':' || start || ':' || source || ':' || reviewed FROM segments ORDER BY id"
        var dumps: [[String]] = []
        for _ in 0..<2 {
            let db = try TrackerDatabase(url: url)
            #expect(try db.schemaVersion() == 3)
            #expect(try Self.catchAll(db, "Agency").id == 4)
            let adopted = try Self.catchAll(db, "Client X")
            #expect(adopted.id == 5 && !adopted.isArchived)
            #expect(try Self.catchAll(db, "Products").name == "Other Products")

            let segments = Dictionary(uniqueKeysWithValues: try db.segments(from: Fixture.at(-1e10), to: .distantFuture).map { ($0.id!, $0.classification) })
            #expect(segments.count == 11)
            #expect(segments[1]?.projectName == "Client Portal")
            #expect(segments[2]?.projectName == "Other Personal Media")
            #expect(segments[4]?.projectName == "Other Products")
            #expect(segments[7]?.projectName == nil && segments[7]?.areaID == nil)
            #expect(segments.values.allSatisfy { ($0.areaID == nil) || $0.projectName != nil })
            dumps.append(try db.sync { try $0.query(dump) { $0.string(0) } })
        }
        #expect(dumps[0] == dumps[1])
    }
}
