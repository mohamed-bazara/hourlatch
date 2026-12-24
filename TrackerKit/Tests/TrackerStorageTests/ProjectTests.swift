import Foundation
import Testing
import TrackerCore
@testable import TrackerStorage

@Suite("Projects")
struct ProjectTests {
    @Test("Segments resolve project names case-insensitively; organization only for new projects")
    func resolutionFromSegments() throws {
        let db = try TrackerDatabase.inMemory()
        let first = try db.insertSegment(Fixture.segment(from: 0, to: 10, classification: Fixture.classification(project: "Client Portal", organization: "Agency")))
        let second = try db.insertSegment(Fixture.segment(from: 10, to: 20, classification: Fixture.classification(project: "  CLIENT PORTAL ", organization: "Products")))

        let projects = try db.projects().filter { !$0.isCatchAll }
        #expect(projects.count == 1)
        #expect(projects.first?.name == "Client Portal")
        #expect(projects.first?.organization == "Agency")
        #expect(try db.segment(id: second)?.classification.projectName == "Client Portal")
        // The segment keeps its own organization.
        #expect(try db.segment(id: second)?.classification.organization == "Products")
        #expect(try db.segment(id: first)?.classification.projectName == "Client Portal")
    }

    @Test("Umlauts and decomposed (NFD) names match the same project")
    func unicodeNames() throws {
        let db = try TrackerDatabase.inMemory()
        let created = try db.upsertProject(name: "Müller Bäckerei", organization: "Agency", now: Fixture.t0)
        let upper = try db.upsertProject(name: "MÜLLER BÄCKEREI", organization: nil)
        let decomposed = try db.upsertProject(name: "Mu\u{0308}ller Ba\u{0308}ckerei", organization: nil)
        #expect(upper == created)
        #expect(decomposed == created)
        #expect(try db.project(named: "müller bäckerei") == created)
        #expect(try db.projects().filter { !$0.isCatchAll }.count == 1)
        #expect(created.createdAt == Fixture.t0)
        #expect(created.keywords.isEmpty)
        #expect(created.isArchived == false)
    }

    @Test("Empty project names are ignored or refused")
    func emptyNames() throws {
        let db = try TrackerDatabase.inMemory()
        let id = try db.insertSegment(Fixture.segment(from: 0, to: 10, classification: Fixture.classification(project: "   ")))
        #expect(try db.segment(id: id)?.classification.projectName == nil)
        #expect(try db.projects().allSatisfy(\.isCatchAll))
        #expect(try db.project(named: "") == nil)
        #expect(throws: TrackerDatabaseError.self) { try db.upsertProject(name: " ", organization: nil) }
    }

    @Test("updateProject saves all fields and archived projects are filtered")
    func update() throws {
        let db = try TrackerDatabase.inMemory()
        var project = try db.upsertProject(name: "alpha", organization: nil)
        let other = try db.upsertProject(name: "Beta", organization: "Agency")
        let segmentID = try db.insertSegment(Fixture.segment(from: 0, to: 10, classification: Fixture.classification(project: "alpha")))

        project.name = "Alpha GmbH"
        project.organization = "Products"
        project.keywords = ["alpha", "α-portal"]
        project.isArchived = true
        try db.updateProject(project)

        // A rename keeps the old name as folder hint (folders and repositories with that name still match).
        project.folders = ["alpha"]
        #expect(try db.project(id: try #require(project.id)) == project)
        #expect(try db.projects().filter { !$0.isCatchAll }.map(\.name) == ["Beta"])
        #expect(try db.projects(includeArchived: true).filter { !$0.isCatchAll }.map(\.name) == ["Alpha GmbH", "Beta"])
        #expect(try db.segment(id: segmentID)?.classification.projectName == "Alpha GmbH")

        var clash = project
        clash.name = "BETA"
        #expect {
            try db.updateProject(clash)
        } throws: { ($0 as? TrackerDatabaseError)?.kind == .invalidArgument }

        var missing = other
        missing.id = 999
        missing.name = "Epsilon"
        #expect {
            try db.updateProject(missing)
        } throws: { ($0 as? TrackerDatabaseError)?.kind == .notFound }
    }

    @Test("Deleting a project keeps its segments; without area they have no project")
    func delete() throws {
        let db = try TrackerDatabase.inMemory()
        let segmentID = try db.insertSegment(Fixture.segment(from: 0, to: 10, classification: Fixture.classification(project: "Gamma")))
        let project = try #require(try db.project(named: "gamma"))
        try db.deleteProject(id: try #require(project.id))
        let segment = try #require(try db.segment(id: segmentID))
        #expect(segment.classification.projectName == nil)
        #expect(try db.projects(includeArchived: true).allSatisfy(\.isCatchAll))
    }
}
