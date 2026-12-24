import Foundation
import Testing
import TrackerCore
@testable import TrackerClassification

@Suite("Retroactive privacy zones")
struct RetroactivePrivacyZonesTests {
    static let unclear = Classification(categoryID: "research", scope: .work, projectName: "Other", organization: "Agency",
                                        activityType: .research, confidence: 0.4, source: .fallback, needsReview: true)

    static func segment(
        id: Int64,
        bundleID: String = Fixture.Bundle.safari,
        appName: String = "Safari",
        domain: String?,
        url: String? = nil,
        classification: Classification = unclear
    ) -> ActivitySegment {
        ActivitySegment(
            id: id, start: Fixture.now, end: Fixture.now.addingTimeInterval(60), bundleID: bundleID, appName: appName,
            domain: domain, classification: classification,
            detail: url.map { SegmentDetail(windowTitle: "Umsätze", url: $0, documentPath: nil, topic: "Bank", createdAt: Fixture.now) }
        )
    }

    static let zones: PrivacyZones = {
        var zones = PrivacyZones(bundleIDs: [], appNames: [], domains: [], domainKeywords: [])
        zones.domains = ["sparkasse-musterstadt.de", "banking.example-bank.de"]
        zones.appNames = ["Kontoführung"]
        return zones
    }()

    @Test("Only added entries trigger a scrub")
    func gainedEntries() {
        let old = PrivacyZones.defaults
        var added = old
        added.domains.append("sparkasse-musterstadt.de")
        #expect(RetroactivePrivacyZones.gainedEntries(from: old, to: added))
        #expect(!RetroactivePrivacyZones.gainedEntries(from: added, to: old), "removing an entry needs no scrub")
        #expect(!RetroactivePrivacyZones.gainedEntries(from: old, to: old))

        var differentCase = old
        differentCase.domains = old.domains.map { " \($0.uppercased())" }
        #expect(!RetroactivePrivacyZones.gainedEntries(from: old, to: differentCase))

        var keyword = old
        keyword.domainKeywords.append("volksbank")
        #expect(RetroactivePrivacyZones.gainedEntries(from: old, to: keyword))
        var app = old
        app.bundleIDs.append("com.example.bank")
        #expect(RetroactivePrivacyZones.gainedEntries(from: old, to: app))
    }

    @Test("Segments of a new zone get the zone classification; others and existing zones are left alone")
    func reclassifications() {
        let segments = [
            Self.segment(id: 1, domain: "sparkasse-musterstadt.de", url: "https://www.sparkasse-musterstadt.de/umsaetze"),
            // Stored registrable domain is broader than the zone: matched by the host of the detail URL.
            Self.segment(id: 2, domain: "example-bank.de", url: "https://banking.example-bank.de/konto"),
            Self.segment(id: 3, domain: "example-bank.de", url: "https://www.example-bank.de/"),
            // Detail already purged: the long-term domain still matches.
            Self.segment(id: 4, domain: "sparkasse-musterstadt.de"),
            Self.segment(id: 5, bundleID: "com.apple.Safari.WebApp.1234", appName: "Kontoführung", domain: nil),
            Self.segment(id: 6, domain: "spiegel.de", url: "https://www.spiegel.de/"),
            Self.segment(id: 7, domain: "sparkasse-musterstadt.de", classification: PrivacyZoneKind.personalFinance.classification),
        ]
        let changes = RetroactivePrivacyZones.reclassifications(of: segments, zones: Self.zones)
        #expect(changes.map(\.segmentID) == [1, 2, 4, 5])
        for change in changes {
            #expect(change.classification.isPrivacyZone)
            #expect(change.classification.topic == nil)
            #expect(!change.classification.needsReview)
            #expect(change.classification.source == .privacyZone)
        }
        #expect(changes.first?.classification == PrivacyZoneKind.personalFinance.classification)
    }

    @Test("Contexts are matched by app, host and registrable domain")
    func contextMatching() {
        let bank = ContextFeatures(bundleID: Fixture.Bundle.safari, appName: "Safari", isBrowser: true,
                                   host: "banking.example-bank.de", domain: "example-bank.de")
        let other = ContextFeatures(bundleID: Fixture.Bundle.safari, appName: "Safari", isBrowser: true,
                                    host: "www.example-bank.de", domain: "example-bank.de")
        let app = ContextFeatures(bundleID: "com.apple.Safari.WebApp.1234", appName: "Kontoführung")
        #expect(RetroactivePrivacyZones.contains(bank, zones: Self.zones))
        #expect(!RetroactivePrivacyZones.contains(other, zones: Self.zones))
        #expect(RetroactivePrivacyZones.contains(app, zones: Self.zones))
    }
}
