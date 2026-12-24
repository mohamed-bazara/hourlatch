import Foundation
import Testing
import TrackerCore
@testable import TrackerStorage

@Suite("24 h details and purge")
struct DetailTests {
    @Test("Details are only returned with includeDetails; the classification topic is the permanent one")
    func detailsOnRequest() throws {
        let db = try TrackerDatabase.inMemory()
        let detail = Fixture.detail(topic: "Research: solar storage", createdAt: 5)
        let id = try db.insertSegment(Fixture.segment(from: 0, to: 60, classification: Fixture.classification(topic: "ignored, detail has a topic"), detail: detail))

        let plain = try #require(try db.segment(id: id))
        #expect(plain.detail == nil)
        #expect(plain.classification.topic == "ignored, detail has a topic")
        #expect(try db.segments(from: Fixture.at(0), to: Fixture.at(60)).first?.detail == nil)

        let full = try #require(try db.segment(id: id, includeDetails: true))
        #expect(full.detail == detail)
        #expect(full.classification.topic == "ignored, detail has a topic")
        #expect(full.detail?.topic == "Research: solar storage")
        #expect(try db.segments(from: Fixture.at(0), to: Fixture.at(60), includeDetails: true).first?.detail == detail)
        #expect(try db.latestSegment(includeDetails: true)?.detail == detail)
    }

    @Test("A classification topic without detail becomes a topic-only detail")
    func topicOnly() throws {
        let db = try TrackerDatabase.inMemory()
        let id = try db.insertSegment(Fixture.segment(from: 30, to: 60, classification: Fixture.classification(topic: "Proposal Client X")))
        let loaded = try #require(try db.segment(id: id, includeDetails: true))
        #expect(loaded.detail == SegmentDetail(windowTitle: nil, url: nil, documentPath: nil, topic: "Proposal Client X", createdAt: Fixture.at(30)))
        #expect(loaded.classification.topic == "Proposal Client X")

        let withoutTopic = try db.insertSegment(Fixture.segment(from: 60, to: 90))
        #expect(try db.segment(id: withoutTopic, includeDetails: true)?.detail == nil)
    }

    @Test("Privacy-zone segments never get details")
    func privacyZone() throws {
        let db = try TrackerDatabase.inMemory()
        let zone = Fixture.classification(category: BuiltInCategory.finance.id, source: .privacyZone, topic: "Kontostand", isPrivacyZone: true)
        let id = try db.insertSegment(Fixture.segment(from: 0, to: 60, domain: "sparkasse.de", classification: zone, detail: Fixture.detail()))
        #expect(try db.rowCount("segment_details") == 0)
        #expect(try db.upsertDetail(segmentID: id, Fixture.detail()) == false)
        #expect(try db.rowCount("segment_details") == 0)

        // Re-classifying an ordinary segment as privacy zone removes its detail.
        let other = try db.insertSegment(Fixture.segment(from: 60, to: 120, detail: Fixture.detail()))
        #expect(try db.rowCount("segment_details") == 1)
        try db.updateClassification(segmentID: other, zone)
        #expect(try db.rowCount("segment_details") == 0)
        #expect(try db.segment(id: other, includeDetails: true)?.classification.isPrivacyZone == true)
    }

    @Test("upsertDetail merges fields and keeps the oldest createdAt")
    func upsertMerge() throws {
        let db = try TrackerDatabase.inMemory()
        let id = try db.insertSegment(Fixture.segment(from: 0, to: 60))
        #expect(try db.upsertDetail(segmentID: id, Fixture.detail(title: "Titel A", url: nil, path: nil, createdAt: 100)))
        #expect(try db.upsertDetail(segmentID: id, Fixture.detail(title: nil, url: "https://example.com/a", path: nil, topic: "Topic", createdAt: 200)))
        #expect(try db.upsertDetail(segmentID: id, SegmentDetail(windowTitle: nil, url: nil, documentPath: nil, topic: nil, createdAt: Fixture.t0)) == false)

        let detail = try #require(try db.segment(id: id, includeDetails: true)?.detail)
        #expect(detail == SegmentDetail(windowTitle: "Titel A", url: "https://example.com/a", documentPath: nil, topic: "Topic", createdAt: Fixture.at(100)))

        // A later classification topic replaces the topic but not the rest.
        try db.updateClassification(segmentID: id, Fixture.classification(topic: "New topic"))
        let updated = try #require(try db.segment(id: id, includeDetails: true)?.detail)
        #expect(updated.topic == "New topic")
        #expect(updated.windowTitle == "Titel A")
        #expect(updated.createdAt == Fixture.at(0))

        #expect(throws: TrackerDatabaseError.self) { try db.upsertDetail(segmentID: 999, Fixture.detail()) }
    }

    @Test("purgeExpiredDetails removes old details and cache entries but keeps segments")
    func purge() throws {
        let db = try TrackerDatabase.inMemory()
        let day: TimeInterval = 86_400
        let old = try db.insertSegment(Fixture.segment(from: 0, to: 60, detail: Fixture.detail(createdAt: 0)))
        let fresh = try db.insertSegment(Fixture.segment(from: day, to: day + 60, detail: Fixture.detail(createdAt: day)))
        let oldKey = TrackerDatabase.cacheKey(for: ContextKey(bundleID: "a", domain: nil, projectHint: nil, browserProfile: nil, title: "alt"))
        let freshKey = TrackerDatabase.cacheKey(for: ContextKey(bundleID: "a", domain: nil, projectHint: nil, browserProfile: nil, title: "neu"))
        try db.cacheClassification(Fixture.classification(), forKey: oldKey, now: Fixture.at(0))
        try db.cacheClassification(Fixture.classification(), forKey: freshKey, now: Fixture.at(day))

        let now = Fixture.at(day + 3_600)
        #expect(try db.purgeExpiredDetails(now: now, retention: day) == 2)

        #expect(try db.segment(id: old, includeDetails: true)?.detail == nil)
        #expect(try db.segment(id: old) != nil)
        #expect(try db.segment(id: fresh, includeDetails: true)?.detail != nil)
        #expect(try db.cachedClassification(forKey: oldKey) == nil)
        #expect(try db.cachedClassification(forKey: freshKey) != nil)
        #expect(try db.date(forKey: TrackerDatabase.SettingsKey.lastPurgeAt) == now)

        // Nothing left to purge.
        #expect(try db.purgeExpiredDetails(now: now, retention: day) == 0)
    }

    @Test("Reads with detailsNotBefore never return an expired detail, even before the purge")
    func expiredDetailsAreNotRead() throws {
        let db = try TrackerDatabase.inMemory()
        let day: TimeInterval = 86_400
        let flagged = Fixture.classification(topic: nil, needsReview: true)
        let old = try db.insertSegment(Fixture.segment(from: 0, to: 60, classification: flagged, detail: Fixture.detail(topic: "Alt", createdAt: 0)))
        let fresh = try db.insertSegment(Fixture.segment(from: day, to: day + 60, classification: flagged, detail: Fixture.detail(createdAt: day)))
        // now = day + 30 min, retention 24 h: the old detail (created at 0) expired 30 min ago.
        let cutoff = Fixture.at(1_800)

        let review = try db.segmentsNeedingReview(from: Fixture.at(0), to: Fixture.at(2 * day), detailsNotBefore: cutoff)
        #expect(review.map(\.id) == [old, fresh])
        #expect(review.first?.detail == nil)
        #expect(review.first?.classification.topic == nil)
        #expect(review.last?.detail != nil)

        let range = try db.segments(from: Fixture.at(0), to: Fixture.at(2 * day), includeDetails: true, detailsNotBefore: cutoff)
        #expect(range.map { $0.detail != nil } == [false, true])
        #expect(try db.segment(id: old, includeDetails: true, detailsNotBefore: cutoff)?.detail == nil)
        #expect(try db.segment(id: fresh, includeDetails: true, detailsNotBefore: cutoff)?.detail != nil)
        #expect(try db.latestSegment(includeDetails: true, detailsNotBefore: Fixture.at(day + 1))?.detail == nil)

        // Without a cutoff the stored detail is still returned (it exists until the purge).
        #expect(try db.segment(id: old, includeDetails: true)?.detail != nil)
        #expect(try db.rowCount("segment_details") == 2)
    }

    @Test("Purged content is overwritten in the database file and the WAL is truncated")
    func purgeOverwritesContent() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("tracker.sqlite")
        let wal = directory.file("tracker.sqlite-wal")
        let marker = "GEHEIM-\(UUID().uuidString)"
        let db = try TrackerDatabase(url: url)
        _ = try db.insertSegment(Fixture.segment(from: 0, to: 60, detail: Fixture.detail(title: marker, url: "https://\(marker).example/x", path: "/tmp/\(marker)")))
        try db.checkpoint()
        #expect(try fileContains(url, marker))

        _ = try db.purgeExpiredDetails(now: Fixture.at(100_000), retention: 86_400)
        #expect(try db.segments(from: Fixture.at(0), to: Fixture.at(60)).count == 1)
        #expect(try !fileContains(url, marker))
        #expect(try !fileContains(wal, marker))
        let walSize = (try FileManager.default.attributesOfItem(atPath: wal.path(percentEncoded: false))[.size] as? NSNumber)?.intValue
        #expect(walSize == 0)
    }

    @Test("deleteAllData empties everything except settings")
    func deleteAll() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("tracker.sqlite")
        let marker = "LOESCHEN-\(UUID().uuidString)"
        let db = try TrackerDatabase(url: url)
        var settings = TrackerSettings()
        settings.backupKeepCount = 3
        try db.saveSettings(settings)
        try db.setValue("1", forKey: "onboardingDone")
        _ = try db.insertSegment(Fixture.segment(from: 0, to: 60, classification: Fixture.classification(project: "Delta"), detail: Fixture.detail(title: marker)))
        _ = try db.insertPresence(PresenceInterval(kind: .idle, start: Fixture.at(0), end: Fixture.at(10)))
        _ = try db.insertRule(ClassificationRule(matcher: .domain("youtube.com"), categoryID: "entertainment", origin: .user, createdAt: Fixture.t0))
        let key = TrackerDatabase.cacheKey(for: ContextKey(bundleID: "a", domain: nil, projectHint: nil, browserProfile: nil, title: nil))
        try db.cacheClassification(Fixture.classification(), forKey: key)
        let clientArea = "Kundenbereich"
        _ = try db.insertArea(Area(name: clientArea, colorHex: "#123456", symbol: "folder", kind: .work,
                                   productivity: .productive, sortOrder: 9, createdAt: Fixture.t0))
        try db.checkpoint()

        try db.deleteAllData()

        for table in ["segments", "segment_details", "presence", "rules", "llm_cache"] {
            #expect(try db.rowCount(table) == 0, "\(table) not empty")
        }
        // Only the fixed "Other" of the default areas is left.
        #expect(try db.projects(includeArchived: true).allSatisfy(\.isCatchAll))
        #expect(try db.loadSettings() == settings)
        #expect(try db.value(forKey: "onboardingDone") == "1")
        #expect(try !fileContains(url, marker))
        // Areas are reset to the defaults; a self-made area is gone.
        #expect(try db.areas(includeArchived: true).map(\.name) == Area.defaults(createdAt: Fixture.t0).map(\.name))
        #expect(try db.area(named: clientArea) == nil)

        // Still usable afterwards.
        let id = try db.insertSegment(Fixture.segment(from: 0, to: 10))
        #expect(try db.segments(from: Fixture.at(0), to: Fixture.at(10)).map(\.id) == [id])
    }
}
