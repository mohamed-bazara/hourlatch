import Foundation
import Testing
import TrackerCore
@testable import TrackerStorage

@Suite("Evening review")
struct ReviewTests {
    @Test("Only unreviewed segments needing review are listed, with details")
    func listing() throws {
        let db = try TrackerDatabase.inMemory()
        let unclear = Fixture.classification(category: BuiltInCategory.research.id, project: "Other", organization: "Agency", source: .fallback, needsReview: true)
        let first = try db.insertSegment(Fixture.segment(from: 0, to: 60, domain: "wikipedia.org", classification: unclear, detail: Fixture.detail(topic: "Research: solar storage")))
        _ = try db.insertSegment(Fixture.segment(from: 60, to: 120))
        _ = try db.insertSegment(Fixture.segment(from: 120, to: 180, classification: unclear, reviewed: true))
        let second = try db.insertSegment(Fixture.segment(from: 180, to: 240, classification: unclear))
        _ = try db.insertSegment(Fixture.segment(from: 10_000, to: 10_060, classification: unclear))

        let pending = try db.segmentsNeedingReview(from: Fixture.at(0), to: Fixture.at(1_000))
        #expect(pending.map(\.id) == [first, second])
        #expect(pending.first?.detail?.topic == "Research: solar storage")
        // The detail topic (24 h, may be a title) is not the permanent classification topic.
        #expect(pending.first?.classification.topic == nil)
        #expect(pending.last?.detail == nil)
    }

    @Test("applyReview sets the classification, reviewed and clears needsReview")
    func apply() throws {
        let db = try TrackerDatabase.inMemory()
        let unclear = Fixture.classification(category: BuiltInCategory.research.id, project: "Other", organization: "Agency", source: .fallback, needsReview: true)
        let a = try db.insertSegment(Fixture.segment(from: 0, to: 60, classification: unclear, detail: Fixture.detail()))
        let b = try db.insertSegment(Fixture.segment(from: 60, to: 120, classification: unclear))
        let untouched = try db.insertSegment(Fixture.segment(from: 120, to: 180, classification: unclear))

        let verdict = Fixture.classification(
            category: BuiltInCategory.entertainment.id, scope: .personal, project: nil, organization: nil,
            activity: .other, confidence: 1, source: .manual, needsReview: true, stateOverride: .pause
        )
        #expect(try db.applyReview(segmentIDs: [a, b, 999], classification: verdict) == 2)

        for id in [a, b] {
            let segment = try #require(try db.segment(id: id))
            #expect(segment.reviewed)
            #expect(segment.classification.needsReview == false)
            #expect(segment.classification.stateOverride == .pause)
            #expect(segment.classification.categoryID == BuiltInCategory.entertainment.id)
            #expect(segment.classification.scope == .personal)
            #expect(segment.classification.projectName == nil)
            #expect(segment.classification.source == .manual)
        }
        // The detail of `a` survives the review (topic nil keeps what is stored).
        #expect(try db.segment(id: a, includeDetails: true)?.detail != nil)
        #expect(try db.segmentsNeedingReview(from: Fixture.at(0), to: Fixture.at(1_000)).map(\.id) == [untouched])

        // Review with a project assigns (and creates) it.
        let work = Fixture.classification(category: BuiltInCategory.research.id, project: "Solar GmbH", organization: "Agency", source: .manual)
        #expect(try db.applyReview(segmentIDs: [untouched], classification: work) == 1)
        #expect(try db.segment(id: untouched)?.classification.projectName == "Solar GmbH")
        #expect(try db.project(named: "solar gmbh")?.organization == "Agency")
        #expect(try db.segmentsNeedingReview(from: Fixture.at(0), to: Fixture.at(1_000)).isEmpty)
        #expect(try db.applyReview(segmentIDs: [], classification: work) == 0)
    }

    @Test("A review without explicit area derives it from the new project, or clears it")
    func reviewRederivesArea() throws {
        let db = try TrackerDatabase.inMemory()
        let agency = try #require(try db.area(named: "Agency")?.id)
        let consumption = try #require(try db.area(named: Area.consumptionAreaName)?.id)
        let products = try #require(try db.area(named: "Products")?.id)
        // The project's area wins over the organization's.
        try db.insertProject(Project(name: "Client Portal", organization: "Agency", areaID: products, createdAt: Fixture.at(0)))

        var entertainment = Fixture.classification(category: BuiltInCategory.entertainment.id, scope: .personal,
                                                   activity: .consumption, needsReview: true)
        entertainment.areaID = consumption
        let a = try db.insertSegment(Fixture.segment(from: 0, to: 60, classification: entertainment))
        var work = Fixture.classification(category: BuiltInCategory.research.id, project: "Client Portal", organization: "Agency", source: .manual)
        work.areaID = nil
        #expect(try db.applyReview(segmentIDs: [a], classification: work) == 1)
        #expect(try db.segment(id: a)?.classification.areaID == products)

        var workSegment = Fixture.classification(project: "Client Portal", organization: "Agency", needsReview: true)
        workSegment.areaID = agency
        let b = try db.insertSegment(Fixture.segment(from: 60, to: 120, classification: workSegment))
        let distraction = Fixture.classification(category: BuiltInCategory.entertainment.id, scope: .personal, project: nil,
                                                  organization: nil, source: .manual, stateOverride: .distraction)
        #expect(try db.applyReview(segmentIDs: [b], classification: distraction) == 1)
        #expect(try db.segment(id: b)?.classification.areaID == nil)
    }

    @Test("An explicit area assignment is stored on every segment of the group, with project and activity")
    func explicitAreaAssignment() throws {
        let db = try TrackerDatabase.inMemory()
        let hobbies = try #require(try db.area(named: "Personal Hobbies")?.id)
        try db.insertProject(Project(name: "Guitar", areaID: hobbies, createdAt: Fixture.at(0)))
        let unclear = Fixture.classification(category: BuiltInCategory.entertainment.id, scope: .personal, activity: .consumption,
                                             source: .builtInRule, needsReview: true)
        let ids = try (0..<3).map { index in
            try db.insertSegment(Fixture.segment(from: Double(index) * 100, to: Double(index) * 100 + 60, domain: "youtube.com",
                                                 classification: unclear))
        }
        var assigned = Fixture.classification(category: BuiltInCategory.entertainment.id, scope: .personal, project: "Guitar",
                                              organization: nil, activity: .learning, confidence: 1, source: .manual)
        assigned.areaID = hobbies
        #expect(try db.applyReview(segmentIDs: ids, classification: assigned) == 3)
        for id in ids {
            let segment = try #require(try db.segment(id: id))
            #expect(segment.reviewed)
            #expect(segment.classification.areaID == hobbies)
            #expect(segment.classification.projectName == "Guitar")
            #expect(segment.classification.activityType == .learning)
            #expect(segment.classification.stateOverride == nil)
        }
        // No duplicate project was created.
        #expect(try db.projects().filter { $0.name == "Guitar" }.count == 1)
    }
}
