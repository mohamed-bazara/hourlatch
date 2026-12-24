import Foundation
import Testing
import TrackerCore
@testable import TrackerStorage

/// Storage for "Areas & Projects" (docs/11, step 3): delete only without recorded time, move projects with history.
@Suite("Area management")
struct AreaManagementTests {
    @Test("An area with recorded time cannot be deleted; an empty one can, its projects become unassigned")
    func deleteArea() throws {
        let db = try TrackerDatabase.inMemory()
        let music = try db.insertArea(AreaTests.area("Musik"))
        let musicID = try #require(music.id)
        let project = try db.insertProject(Project(name: "Guitar", areaID: musicID, createdAt: Fixture.t0))
        #expect(try db.hasRecordedTime(areaID: musicID) == false)

        let agency = try #require(try db.area(named: "Agency")?.id)
        var classification = Fixture.classification(organization: "Agency")
        classification.areaID = agency
        _ = try db.insertSegment(Fixture.segment(from: 0, to: 60, classification: classification))
        #expect(try db.hasRecordedTime(areaID: agency))
        #expect(throws: TrackerDatabaseError.self) { try db.deleteArea(id: agency) }
        #expect(try db.area(id: agency) != nil)

        try db.deleteArea(id: musicID)
        #expect(try db.area(id: musicID) == nil)
        #expect(try db.project(id: project.id!)?.areaID == nil)
        #expect(throws: TrackerDatabaseError.self) { try db.deleteArea(id: musicID) }
    }

    @Test("Moving a project moves its recorded time and follows the organization")
    func moveProject() throws {
        let db = try TrackerDatabase.inMemory()
        let agency = try #require(try db.area(named: "Agency")?.id)
        let products = try #require(try db.area(named: "Products")?.id)
        let hobbys = try #require(try db.area(named: "Personal Hobbies")?.id)
        let project = try db.insertProject(Project(name: "Website", organization: "Agency", areaID: agency, createdAt: Fixture.t0))
        var classification = Fixture.classification(project: "Website", organization: "Agency")
        classification.areaID = agency
        let segmentID = try db.insertSegment(Fixture.segment(from: 0, to: 60, classification: classification))
        let other = try db.insertSegment(Fixture.segment(from: 60, to: 120, classification: classification.with(project: nil)))

        let moved = try db.moveProject(id: project.id!, toArea: products)
        #expect(moved.areaID == products)
        #expect(moved.organization == "Products")
        #expect(try db.project(id: project.id!) == moved)
        #expect(try db.segment(id: segmentID)?.classification.areaID == products)
        #expect(try db.segment(id: segmentID)?.classification.organization == "Products")
        #expect(try db.segment(id: other)?.classification.areaID == agency)

        let personal = try db.moveProject(id: project.id!, toArea: hobbys)
        #expect(personal.organization == nil)
        #expect(try db.segment(id: segmentID)?.classification.areaID == hobbys)

        let unassigned = try db.moveProject(id: project.id!, toArea: nil)
        #expect(unassigned.areaID == nil)
        #expect(try db.segment(id: segmentID)?.classification.areaID == nil)
        #expect(throws: TrackerDatabaseError.self) { try db.moveProject(id: project.id!, toArea: 999) }
    }
}

extension AreaManagementTests {
    static func rule(project: String?, organization: String?) -> ClassificationRule {
        ClassificationRule(
            matcher: .domain("portal.example"), scope: .work, projectName: project, organization: organization,
            needsReview: false, priority: 10, origin: .learned, createdAt: Fixture.t0
        )
    }

    @Test("Renaming a project renames rule references and keeps the old name as folder hint")
    func renameProject() throws {
        let db = try TrackerDatabase.inMemory()
        var project = try db.insertProject(Project(name: "client-alpha", folders: ["/Users/me/Developer/client-alpha"], createdAt: Fixture.t0))
        let ruleID = try db.upsertLearnedRule(Self.rule(project: "Client-Alpha", organization: "Agency"))
        project.name = "Buchungsportal"
        try db.updateProject(project)
        let stored = try #require(try db.project(id: project.id!))
        #expect(stored.name == "Buchungsportal")
        #expect(stored.folders == ["/Users/me/Developer/client-alpha", "client-alpha"])
        #expect(try db.rules().first { $0.id == ruleID }?.projectName == "Buchungsportal")

        // Saving again without a rename changes nothing more.
        try db.updateProject(stored)
        #expect(try db.project(id: project.id!)?.folders.count == 2)
    }

    @Test("Moving a project moves the area of its rules; renaming an area renames the organization")
    func rulesFollow() throws {
        let db = try TrackerDatabase.inMemory()
        let agency = try #require(try db.area(named: "Agency"))
        let products = try #require(try db.area(named: "Products")?.id)
        let project = try db.insertProject(Project(name: "Website", organization: "Agency", areaID: agency.id, createdAt: Fixture.t0))
        let ruleID = try db.upsertLearnedRule(Self.rule(project: "Website", organization: "Agency"))
        let otherID = try db.upsertLearnedRule(ClassificationRule(
            matcher: .domain("other.example"), scope: .work, organization: "Agency",
            needsReview: false, priority: 10, origin: .learned, createdAt: Fixture.t0
        ))

        try db.moveProject(id: project.id!, toArea: products)
        let moved = try #require(try db.rules().first { $0.id == ruleID })
        #expect(moved.areaID == products)
        #expect(moved.organization == "Products")

        var renamed = agency
        renamed.name = "Agency GmbH"
        try db.updateArea(renamed)
        #expect(try db.rules().first { $0.id == otherID }?.organization == "Agency GmbH")
        #expect(try db.area(named: "Agency GmbH")?.id == agency.id)
    }

    @Test("A classification with a renamed project's old name resolves to the renamed project")
    func staleNameAfterRename() throws {
        let db = try TrackerDatabase.inMemory()
        let agency = try #require(try db.area(named: "Agency")?.id)
        var project = try db.insertProject(Project(name: "client-alpha", organization: "Agency", areaID: agency, createdAt: Fixture.t0))
        project.name = "Buchungsportal"
        try db.updateProject(project)
        let count = try db.projects(includeArchived: true).count

        let classification = Fixture.classification(project: "Client-Alpha", organization: "Agency")
        let segmentID = try db.insertSegment(Fixture.segment(from: 0, to: 60, classification: classification))
        #expect(try db.projects(includeArchived: true).count == count)
        #expect(try db.segment(id: segmentID)?.classification.projectName == "Buchungsportal")
        #expect(try db.segment(id: segmentID)?.classification.areaID == agency)

        let other = try db.insertSegment(Fixture.segment(from: 60, to: 120, classification: classification.with(project: nil)))
        try db.updateClassification(segmentID: other, classification)
        #expect(try db.projects(includeArchived: true).count == count)
        #expect(try db.segment(id: other)?.classification.projectName == "Buchungsportal")

        // A folder path is no alias: only bare folder names are.
        var withPath = try db.insertProject(Project(name: "Shop", folders: ["/Users/me/Developer/shop-alt"], createdAt: Fixture.t0))
        withPath.folders.append("shop-legacy")
        try db.updateProject(withPath)
        #expect(try db.upsertProject(name: "shop-legacy", organization: nil).id == withPath.id)
        #expect(try db.upsertProject(name: "/Users/me/Developer/shop-alt", organization: nil).id != withPath.id)
    }

    @Test("Moving a shared project only moves its time in its own area")
    func moveSharedProject() throws {
        let db = try TrackerDatabase.inMemory()
        let agency = try #require(try db.area(named: "Agency")?.id)
        let products = try #require(try db.area(named: "Products")?.id)
        let hobbys = try #require(try db.area(named: "Personal Hobbies")?.id)
        let project = try db.insertProject(Project(name: "Shared", organization: "Agency", areaID: agency, createdAt: Fixture.t0))
        var own = Fixture.classification(project: "Shared", organization: "Agency")
        own.areaID = agency
        var foreign = Fixture.classification(project: "Shared", organization: "Products")
        foreign.areaID = products
        let ownID = try db.insertSegment(Fixture.segment(from: 0, to: 60, classification: own))
        let foreignID = try db.insertSegment(Fixture.segment(from: 60, to: 120, classification: foreign))

        try db.moveProject(id: project.id!, toArea: hobbys)
        #expect(try db.segment(id: ownID)?.classification.areaID == hobbys)
        #expect(try db.segment(id: ownID)?.classification.organization == nil)
        #expect(try db.segment(id: foreignID)?.classification.areaID == products)
        #expect(try db.segment(id: foreignID)?.classification.organization == "Products")
    }

    @Test("New time of an archived area's project is unassigned; an explicit area is kept")
    func archivedAreaFallback() throws {
        let db = try TrackerDatabase.inMemory()
        let agency = try #require(try db.area(named: "Agency")?.id)
        _ = try db.insertProject(Project(name: "Website", organization: "Agency", areaID: agency, createdAt: Fixture.t0))
        try db.setAreaArchived(id: agency, true)
        let classification = Fixture.classification(project: "Website", organization: "Agency")
        let segmentID = try db.insertSegment(Fixture.segment(from: 0, to: 60, classification: classification))
        #expect(try db.segment(id: segmentID)?.classification.areaID == nil)
        let orgOnly = try db.insertSegment(Fixture.segment(from: 60, to: 120, classification: classification.with(project: nil)))
        #expect(try db.segment(id: orgOnly)?.classification.areaID == nil)

        var explicit = classification
        explicit.areaID = agency
        let explicitID = try db.insertSegment(Fixture.segment(from: 120, to: 180, classification: explicit))
        #expect(try db.segment(id: explicitID)?.classification.areaID == agency)
    }
}

private extension Classification {
    func with(project: String?) -> Classification {
        var copy = self
        copy.projectName = project
        return copy
    }
}
