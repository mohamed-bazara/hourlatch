import Foundation
import Testing
import TrackerCore
@testable import TrackerStorage

@Suite("Areas, project hints and permanent topics")
struct AreaTests {
    static func area(_ name: String, kind: Scope = .personal) -> Area {
        Area(name: name, colorHex: "#123456", symbol: "music.note", kind: kind, productivity: .neutral, createdAt: Fixture.t0)
    }

    @Test("Insert, update, archive and reorder areas")
    func crud() throws {
        let db = try TrackerDatabase.inMemory()
        let music = try db.insertArea(Self.area("  Musik "))
        #expect(music.name == "Musik")
        #expect(music.sortOrder == 4)
        #expect(try db.area(named: "musik")?.id == music.id)

        #expect(throws: TrackerDatabaseError.self) { try db.insertArea(Self.area("agency")) }
        #expect(throws: TrackerDatabaseError.self) { try db.insertArea(Self.area("  ")) }

        var renamed = music
        renamed.name = "Music & Guitar"
        renamed.colorHex = "#ABCDEF"
        renamed.productivity = .productive
        try db.updateArea(renamed)
        #expect(try db.area(id: music.id!) == renamed)
        renamed.name = "Products"
        #expect(throws: TrackerDatabaseError.self) { try db.updateArea(renamed) }

        try db.setAreaArchived(id: music.id!, true)
        #expect(try db.areas().map(\.name) == ["Agency", "Products", "Personal Hobbies", "Personal Media"])
        #expect(try db.areas(includeArchived: true).count == 5)
        try db.setAreaArchived(id: music.id!, false)

        let ids = try db.areas().map { $0.id! }
        try db.reorderAreas([ids[4], ids[3], ids[2], ids[1], ids[0]])
        #expect(try db.areas().map(\.name) == ["Music & Guitar", "Personal Media", "Personal Hobbies", "Products", "Agency"])
        #expect(throws: TrackerDatabaseError.self) { try db.setAreaArchived(id: 999, true) }
    }

    @Test("Projects store area, color, hints and notes")
    func projectFields() throws {
        let db = try TrackerDatabase.inMemory()
        let agency = try #require(try db.area(named: "Agency")?.id)
        let project = try db.insertProject(Project(
            name: "Client Portal", areaID: agency, colorHex: "#FF0000", keywords: ["portal", " Portal ", ""],
            folders: ["client portal"], domains: ["portal.example"], calendarKeywords: ["Portal-Jour-fixe"],
            notes: "Web portal for clients", createdAt: Fixture.t0
        ))
        var loaded = try #require(try db.project(id: project.id!))
        #expect(loaded.areaID == agency)
        #expect(loaded.keywords == ["portal"])
        #expect(loaded.folders == ["client portal"])
        #expect(loaded.domains == ["portal.example"])
        #expect(loaded.calendarKeywords == ["Portal-Jour-fixe"])
        #expect(loaded.notes == "Web portal for clients")
        #expect(loaded.colorHex == "#FF0000")
        #expect(throws: TrackerDatabaseError.self) { try db.insertProject(Project(name: "client portal", createdAt: Fixture.t0)) }

        loaded.areaID = nil
        loaded.notes = " "
        loaded.domains = []
        try db.updateProject(loaded)
        let updated = try #require(try db.project(id: project.id!))
        #expect(updated.areaID == nil)
        #expect(updated.notes == nil)
        #expect(updated.domains == [])
        #expect(try db.projects(inArea: agency).allSatisfy(\.isCatchAll))

        // A project created from a classification gets the area named like its organization.
        let created = try db.upsertProject(name: "Website", organization: "Products")
        #expect(created.areaID == (try db.area(named: "Products")?.id))

        // Segments take the project's area.
        let id = try db.insertSegment(Fixture.segment(from: 0, to: 60, classification: Fixture.classification(project: "Website")))
        #expect(try db.segment(id: id)?.classification.areaID == created.areaID)
    }

    @Test("A privacy zone added later removes the permanent topics of older segments")
    func clearTopicsInZone() throws {
        let db = try TrackerDatabase.inMemory()
        let bank = try db.insertSegment(Fixture.segment(
            from: 0, to: 60, bundleID: "com.apple.Safari", appName: "Safari", domain: "bank.example",
            classification: Fixture.classification(source: .llm, topic: "Check transfer")
        ))
        let chat = try db.insertSegment(Fixture.segment(
            from: 60, to: 120, bundleID: "net.whatsapp.WhatsApp", appName: "WhatsApp",
            classification: Fixture.classification(source: .llm, topic: "Chat with family")
        ))
        let code = try db.insertSegment(Fixture.segment(from: 120, to: 180, classification: Fixture.classification(source: .llm, topic: "Code: Login page")))
        let zones = PrivacyZones(bundleIDs: ["net.whatsapp.WhatsApp"], appNames: [], domains: ["bank.example"])
        #expect(try db.clearTopics(in: zones) == 2)
        #expect(try db.segment(id: bank)?.classification.topic == nil)
        #expect(try db.segment(id: chat)?.classification.topic == nil)
        #expect(try db.segment(id: code)?.classification.topic == "Code: Login page")
        #expect(try db.clearTopics(in: zones) == 0)
    }

    @Test("Rules store their area")
    func ruleArea() throws {
        let db = try TrackerDatabase.inMemory()
        let hobbies = try #require(try db.area(named: "Personal Hobbies")?.id)
        let id = try db.insertRule(ClassificationRule(matcher: .domain("ultimate-guitar.com"), areaID: hobbies, origin: .user, createdAt: Fixture.t0))
        #expect(try db.rules().first { $0.id == id }?.areaID == hobbies)
    }

    @Test("The permanent topic survives the 24 h purge; privacy zones and reviews behave")
    func permanentTopic() throws {
        let db = try TrackerDatabase.inMemory()
        let id = try db.insertSegment(Fixture.segment(
            from: 0, to: 60,
            classification: Fixture.classification(source: .llm, topic: "Research: solar storage for the garden house"),
            detail: Fixture.detail(createdAt: 0)
        ))
        #expect(try db.segment(id: id)?.classification.topic == "Research: solar storage for the…")

        try db.purgeExpiredDetails(now: Fixture.at(100_000), retention: 86_400)
        let purged = try #require(try db.segment(id: id, includeDetails: true))
        #expect(purged.detail == nil)
        #expect(purged.classification.topic == "Research: solar storage for the…")

        // A nil topic (e.g. a review) keeps the stored one; setTopic replaces it.
        try db.applyReview(segmentIDs: [id], classification: Fixture.classification(source: .manual))
        #expect(try db.segment(id: id)?.classification.topic == "Research: solar storage for the…")
        try db.setTopic(segmentID: id, "Mail to max@example.com about proposal")
        #expect(try db.segment(id: id)?.classification.topic == "Mail to about proposal")
        try db.setTopic(segmentID: id, nil)
        #expect(try db.segment(id: id)?.classification.topic == nil)
        try db.setTopic(segmentID: id, "Planning")

        // Becoming a privacy zone removes the topic; privacy-zone segments never get one.
        try db.updateClassification(segmentID: id, Fixture.classification(source: .privacyZone, isPrivacyZone: true))
        #expect(try db.segment(id: id)?.classification.topic == nil)
        try db.setTopic(segmentID: id, "Planning")
        #expect(try db.segment(id: id)?.classification.topic == nil)
        let zone = try db.insertSegment(Fixture.segment(from: 60, to: 90, classification: Fixture.classification(source: .privacyZone, topic: "Kontostand", isPrivacyZone: true)))
        #expect(try db.segment(id: zone)?.classification.topic == nil)
        #expect(throws: TrackerDatabaseError.self) { try db.setTopic(segmentID: 999, "x") }
    }
}
