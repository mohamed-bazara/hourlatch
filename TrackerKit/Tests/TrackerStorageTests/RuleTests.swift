import Foundation
import Testing
import TrackerCore
@testable import TrackerStorage

@Suite("Rules")
struct RuleTests {
    static let matchers: [RuleMatcher] = [
        .bundleID("com.microsoft.VSCode"),
        .appName("Google Chrome"),
        .domain("youtube.com"),
        .host("mail.google.com"),
        .projectHint("Client Portal"),
        .titleKeyword("Proposal \"Ü\" / 2026"),
        .browserProfile("Alex"),
        .accountEmail("@products.com"),
    ]

    @Test("Every matcher survives the JSON round trip, alone and as second condition", arguments: matchers)
    func matcherRoundTrip(_ matcher: RuleMatcher) throws {
        let db = try TrackerDatabase.inMemory()
        let single = ClassificationRule(matcher: matcher, origin: .learned, createdAt: Fixture.t0)
        let combined = ClassificationRule(matcher: .domain("google.com"), andMatcher: matcher, scope: .personal, origin: .user, createdAt: Fixture.t0)
        let singleID = try db.insertRule(single)
        let combinedID = try db.insertRule(combined)

        let stored = Dictionary(uniqueKeysWithValues: try db.rules().map { ($0.id, $0) })
        var expectedSingle = single
        expectedSingle.id = singleID
        var expectedCombined = combined
        expectedCombined.id = combinedID
        #expect(stored[singleID] == expectedSingle)
        #expect(stored[combinedID] == expectedCombined)
    }

    @Test("Insert, read (priority order), update, hit counts, delete")
    func crud() throws {
        let db = try TrackerDatabase.inMemory()
        let full = ClassificationRule(
            matcher: .domain("youtube.com"), andMatcher: .browserProfile("Alex"),
            categoryID: BuiltInCategory.entertainment.id, scope: .personal, projectName: "Leisure",
            organization: "Agency", activityType: .other, needsReview: false, priority: 5,
            origin: .learned, hitCount: 2, createdAt: Fixture.at(1)
        )
        let minimal = ClassificationRule(matcher: .appName("Notion"), priority: 10, origin: .user, createdAt: Fixture.at(2))
        let fullID = try db.insertRule(full)
        let minimalID = try db.insertRule(minimal)

        var rules = try db.rules()
        #expect(rules.map(\.id) == [minimalID, fullID])
        #expect(rules[0].categoryID == nil)
        #expect(rules[0].scope == nil)
        #expect(rules[0].needsReview == nil)
        #expect(rules[0].activityType == nil)
        #expect(rules[1].needsReview == false)

        var changed = rules[1]
        changed.needsReview = true
        changed.priority = 20
        changed.scope = .work
        changed.andMatcher = nil
        try db.updateRule(changed)
        rules = try db.rules()
        #expect(rules.first == changed)

        try db.incrementRuleHits(ids: [fullID, fullID, minimalID, 999])
        let hits = Dictionary(uniqueKeysWithValues: try db.rules().map { ($0.id, $0.hitCount) })
        #expect(hits[fullID] == 4)
        #expect(hits[minimalID] == 1)

        try db.deleteRule(id: fullID)
        #expect(try db.rules().map(\.id) == [minimalID])

        var missing = changed
        missing.id = 12_345
        #expect {
            try db.updateRule(missing)
        } throws: { ($0 as? TrackerDatabaseError)?.kind == .notFound }
    }

    @Test("Built-in rules are not stored")
    func builtInRefused() throws {
        let db = try TrackerDatabase.inMemory()
        #expect {
            try db.insertRule(ClassificationRule(matcher: .domain("youtube.com"), origin: .builtIn, createdAt: Fixture.t0))
        } throws: { ($0 as? TrackerDatabaseError)?.kind == .invalidArgument }
        #expect(try db.rules().isEmpty)
    }

    @Test("Learned rules are upserted by condition instead of duplicated")
    func upsertLearnedRule() throws {
        let db = try TrackerDatabase.inMemory()
        let first = ClassificationRule(
            matcher: .domain("example.com"), andMatcher: .browserProfile("Agency"),
            categoryID: BuiltInCategory.research.id, scope: .work, projectName: "Client A", organization: "Agency",
            priority: 10, origin: .learned, createdAt: Fixture.at(1)
        )
        let firstID = try db.upsertLearnedRule(first)
        try db.incrementRuleHits(ids: [firstID, firstID])

        // Same condition (different case) → same row, new targets, hit count kept.
        let second = ClassificationRule(
            matcher: .domain("Example.com"), andMatcher: .browserProfile("agency"),
            categoryID: BuiltInCategory.entertainment.id, scope: .personal,
            priority: 0, origin: .learned, createdAt: Fixture.at(2)
        )
        let secondID = try db.upsertLearnedRule(second)
        #expect(secondID == firstID)
        var rules = try db.rules()
        #expect(rules.count == 1)
        #expect(rules[0].categoryID == BuiltInCategory.entertainment.id)
        #expect(rules[0].scope == .personal)
        #expect(rules[0].projectName == nil)
        #expect(rules[0].organization == nil)
        #expect(rules[0].priority == 0)
        #expect(rules[0].hitCount == 2)
        #expect(rules[0].createdAt == Fixture.at(2))

        // A different second condition or none at all is a different rule.
        let plain = ClassificationRule(matcher: .domain("example.com"), scope: .work, origin: .learned, createdAt: Fixture.at(3))
        let plainID = try db.upsertLearnedRule(plain)
        #expect(plainID != firstID)
        rules = try db.rules()
        #expect(rules.count == 2)

        // A user rule with the same condition is not touched; a learned upsert adds its own row.
        let user = ClassificationRule(matcher: .projectHint("Client Portal"), projectName: "Client Portal", origin: .user, createdAt: Fixture.t0)
        let userID = try db.insertRule(user)
        let learned = ClassificationRule(matcher: .projectHint("client portal"), projectName: "Another", origin: .learned, createdAt: Fixture.t0)
        let learnedID = try db.upsertLearnedRule(learned)
        #expect(learnedID != userID)
        #expect(try db.rules().first { $0.id == userID }?.projectName == "Client Portal")

        #expect {
            try db.upsertLearnedRule(user)
        } throws: { ($0 as? TrackerDatabaseError)?.kind == .invalidArgument }
    }

    @Test("Rows with an undecodable matcher are skipped")
    func undecodableMatcher() throws {
        let db = try TrackerDatabase.inMemory()
        _ = try db.insertRule(ClassificationRule(matcher: .appName("Mail"), origin: .user, createdAt: Fixture.t0))
        try db.sync { connection in
            try connection.run("INSERT INTO rules (matcher, origin, created_at) VALUES ('{\"futureCase\":{}}', 'user', 0)")
        }
        #expect(try db.rules().map(\.matcher) == [.appName("Mail")])
    }
}
