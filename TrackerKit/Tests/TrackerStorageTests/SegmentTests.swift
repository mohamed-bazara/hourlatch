import Foundation
import Testing
import TrackerCore
@testable import TrackerStorage

@Suite("Segments")
struct SegmentTests {
    static let classifications: [Classification] = [
        Fixture.classification(),
        Fixture.classification(
            category: BuiltInCategory.research.id, scope: .work, project: "Agency – Other", organization: "Agency",
            activity: .research, confidence: 0.42, source: .fallback, needsReview: true
        ),
        Fixture.classification(
            category: BuiltInCategory.finance.id, scope: .personal, project: nil, organization: nil,
            activity: .admin, confidence: 1, source: .privacyZone, isPrivacyZone: true
        ),
        Fixture.classification(
            category: BuiltInCategory.entertainment.id, scope: .personal, activity: .other, confidence: 0.75,
            source: .manual, stateOverride: .pause
        ),
        Fixture.classification(
            category: BuiltInCategory.meetings.id, scope: .work, project: "Products – General", organization: "Products",
            activity: .meetingFollowUp, confidence: 0.6, source: .llm, needsReview: true, stateOverride: .meeting
        ),
    ]

    @Test("Insert and read back every classification field", arguments: classifications)
    func roundTrip(_ classification: Classification) throws {
        let db = try TrackerDatabase.inMemory()
        let original = Fixture.segment(
            from: 0, to: 125, bundleID: "com.google.Chrome", appName: "Google Chrome", domain: "youtube.com",
            classification: classification, reviewed: true
        )
        let id = try db.insertSegment(original)
        var expected = original
        expected.id = id
        // The legacy organization resolves to the (seeded) area of the same name.
        expected.classification.areaID = try classification.organization.flatMap { try db.area(named: $0)?.id }

        let loaded = try #require(try db.segment(id: id))
        #expect(loaded == expected)
        #expect(try db.segments(from: Fixture.at(0), to: Fixture.at(200)) == [expected])
        #expect(try db.latestSegment() == expected)
    }

    @Test("Range query returns overlapping segments ordered by start")
    func overlap() throws {
        let db = try TrackerDatabase.inMemory()
        let before = try db.insertSegment(Fixture.segment(from: 0, to: 100))
        let touchingStart = try db.insertSegment(Fixture.segment(from: 100, to: 200))
        let overlapStart = try db.insertSegment(Fixture.segment(from: 150, to: 250))
        let inside = try db.insertSegment(Fixture.segment(from: 300, to: 400))
        let overlapEnd = try db.insertSegment(Fixture.segment(from: 450, to: 600))
        let touchingEnd = try db.insertSegment(Fixture.segment(from: 500, to: 700))
        let enclosing = try db.insertSegment(Fixture.segment(from: 50, to: 900))

        let ids = try db.segments(from: Fixture.at(200), to: Fixture.at(500)).map(\.id)
        #expect(ids == [enclosing, overlapStart, inside, overlapEnd])
        #expect(!ids.contains(before))
        #expect(!ids.contains(touchingStart))
        #expect(!ids.contains(touchingEnd))
    }

    @Test("A long segment that started long before the range is found (also after reopen)")
    func longSegment() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("tracker.sqlite")
        let day: TimeInterval = 86_400
        var longID: Int64 = 0
        do {
            let db = try TrackerDatabase(url: url)
            _ = try db.insertSegment(Fixture.segment(from: 0, to: 60))
            // Loads the span cache with a short span …
            #expect(try db.segments(from: Fixture.at(10 * day), to: Fixture.at(11 * day)).isEmpty)
            // … then a segment grows to three days.
            longID = try db.insertSegment(Fixture.segment(from: 7 * day, to: 7 * day + 60))
            #expect(try db.segments(from: Fixture.at(10 * day), to: Fixture.at(11 * day)).isEmpty)
            try db.updateSegmentEnd(id: longID, end: Fixture.at(10 * day + 30))
            #expect(try db.segments(from: Fixture.at(10 * day), to: Fixture.at(11 * day)).map(\.id) == [longID])
        }
        let reopened = try TrackerDatabase(url: url)
        #expect(try reopened.segments(from: Fixture.at(10 * day), to: Fixture.at(11 * day)).map(\.id) == [longID])
    }

    @Test("Updating the end and the classification")
    func updates() throws {
        let db = try TrackerDatabase.inMemory()
        let id = try db.insertSegment(Fixture.segment(from: 0, to: 5, classification: Fixture.classification(project: "Alpha")))
        try db.updateSegmentEnd(id: id, end: Fixture.at(65))
        #expect(try db.segment(id: id)?.end == Fixture.at(65))

        let updated = Fixture.classification(
            category: BuiltInCategory.ai.id, scope: .work, project: "Beta", organization: "Products",
            activity: .planning, confidence: 0.8, source: .llm, needsReview: true, stateOverride: .work
        )
        try db.updateClassification(segmentID: id, updated)
        let loaded = try #require(try db.segment(id: id))
        var expectedUpdate = updated
        expectedUpdate.areaID = try db.area(named: "Products")?.id
        #expect(expectedUpdate.areaID != nil)
        #expect(loaded.classification == expectedUpdate)
        #expect(loaded.reviewed == false)
        #expect(try db.project(named: "Beta")?.organization == "Products")

        #expect(throws: TrackerDatabaseError.self) { try db.updateSegmentEnd(id: 999, end: Fixture.t0) }
        #expect(throws: TrackerDatabaseError.self) { try db.updateClassification(segmentID: 999, updated) }
    }

    @Test("latestSegment returns the one with the latest start")
    func latest() throws {
        let db = try TrackerDatabase.inMemory()
        #expect(try db.latestSegment() == nil)
        _ = try db.insertSegment(Fixture.segment(from: 100, to: 200))
        let last = try db.insertSegment(Fixture.segment(from: 300, to: 301))
        _ = try db.insertSegment(Fixture.segment(from: 0, to: 1000))
        #expect(try db.latestSegment()?.id == last)
    }

    @Test("earliestSegmentStart returns the smallest start, nil without segments")
    func earliest() throws {
        let db = try TrackerDatabase.inMemory()
        #expect(try db.earliestSegmentStart() == nil)
        _ = try db.insertSegment(Fixture.segment(from: 300, to: 400))
        _ = try db.insertSegment(Fixture.segment(from: 100, to: 200))
        #expect(try db.earliestSegmentStart() == Fixture.at(100))
    }

    @Test("deleteSegments removes overlapping segments and their details")
    func deleteRange() throws {
        let db = try TrackerDatabase.inMemory()
        let keep = try db.insertSegment(Fixture.segment(from: 0, to: 100, detail: Fixture.detail()))
        let gone = try db.insertSegment(Fixture.segment(from: 100, to: 200, detail: Fixture.detail()))
        let alsoGone = try db.insertSegment(Fixture.segment(from: 150, to: 400))
        #expect(try db.rowCount("segment_details") == 2)

        #expect(try db.deleteSegments(from: Fixture.at(120), to: Fixture.at(300)) == 2)
        #expect(try db.segment(id: gone) == nil)
        #expect(try db.segment(id: alsoGone) == nil)
        #expect(try db.segment(id: keep) != nil)
        #expect(try db.rowCount("segment_details") == 1)
    }

    @Test("Presence intervals: insert, extend, overlap query, delete")
    func presence() throws {
        let db = try TrackerDatabase.inMemory()
        let idle = try db.insertPresence(PresenceInterval(kind: .idle, start: Fixture.at(0), end: Fixture.at(200)))
        let meeting = try db.insertPresence(PresenceInterval(kind: .meeting, start: Fixture.at(300), end: Fixture.at(310), label: "Zoom"))
        let background = try db.insertPresence(PresenceInterval(kind: .backgroundWork, start: Fixture.at(400), end: Fixture.at(500), label: "Claude Code"))
        try db.updatePresenceEnd(id: meeting, end: Fixture.at(3_900))

        let found = try db.presence(from: Fixture.at(250), to: Fixture.at(450))
        #expect(found.map(\.id) == [meeting, background])
        #expect(found.first == PresenceInterval(id: meeting, kind: .meeting, start: Fixture.at(300), end: Fixture.at(3_900), label: "Zoom"))
        #expect(try db.presence(from: Fixture.at(3_800), to: Fixture.at(4_000)).map(\.id) == [meeting])
        #expect(try db.presence(from: Fixture.at(0), to: Fixture.at(10)).map(\.id) == [idle])

        for kind in PresenceKind.allCases {
            _ = try db.insertPresence(PresenceInterval(kind: kind, start: Fixture.at(10_000), end: Fixture.at(10_001)))
        }
        #expect(try db.presence(from: Fixture.at(10_000), to: Fixture.at(10_001)).map(\.kind) == PresenceKind.allCases)

        #expect(try db.deletePresence(from: Fixture.at(0), to: Fixture.at(350)) == 2)
        #expect(throws: TrackerDatabaseError.self) { try db.updatePresenceEnd(id: idle, end: Fixture.t0) }
    }

    @Test("Range queries use the start index without a sort step")
    func queryPlans() throws {
        let db = try TrackerDatabase.inMemory()
        func plan(_ sql: String, bindings: Int = 3) throws -> String {
            try db.sync { connection in
                try connection.query("EXPLAIN QUERY PLAN " + sql, Array(repeating: 0.0, count: bindings)) { $0.string(3) }
            }.joined(separator: " | ")
        }
        for (sql, bindings) in [(SegmentSQL.range, 3), (SegmentSQL.rangeWithDetails, 4)] {
            let text = try plan(sql, bindings: bindings)
            #expect(text.contains("USING INDEX segments_start"), "\(text)")
            #expect(!text.contains("TEMP B-TREE"), "\(text)")
        }
        let review = try plan(SegmentSQL.needingReview, bindings: 4)
        #expect(review.contains("USING INDEX segments_needs_review"), "\(review)")
        #expect(!review.contains("TEMP B-TREE"), "\(review)")
        let presence = try plan(PresenceSQL.range)
        #expect(presence.contains("USING INDEX presence_start"), "\(presence)")
        #expect(!presence.contains("TEMP B-TREE"), "\(presence)")
    }

    @Test("Concurrent writers and readers are serialized")
    func concurrency() async throws {
        let db = try TrackerDatabase.inMemory()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for index in 0..<50 {
                        let start = TimeInterval(worker * 1_000 + index * 10)
                        let id = try db.insertSegment(Fixture.segment(
                            from: start, to: start + 5,
                            classification: Fixture.classification(project: "Project \(worker % 3)")
                        ))
                        try db.updateSegmentEnd(id: id, end: Fixture.at(start + 9))
                        _ = try db.segments(from: Fixture.at(start), to: Fixture.at(start + 10))
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(try db.segments(from: Fixture.at(0), to: Fixture.at(100_000)).count == 400)
        #expect(try db.projects().filter { !$0.isCatchAll }.count == 3)
    }
}
