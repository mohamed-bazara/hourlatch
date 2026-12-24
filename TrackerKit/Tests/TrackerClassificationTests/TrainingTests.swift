import Foundation
import Testing
import TrackerCore
@testable import TrackerClassification

@Suite("Training inbox")
struct TrainingInboxTests {
    static let range = DateInterval(start: Fixture.now, duration: 7 * 86_400)
    static let certain = Classification(categoryID: "coding", scope: .work, projectName: "Acme", areaID: 1,
                                        activityType: .implementation, confidence: 0.9, source: .projectRule)
    static let builtIn = Classification(categoryID: "entertainment", scope: .personal, areaID: 4, activityType: .consumption,
                                        confidence: 0.9, source: .builtInRule)

    static func segment(
        _ id: Int64, from start: TimeInterval, to end: TimeInterval, bundleID: String = Fixture.Bundle.safari,
        domain: String? = "youtube.com", topic: String? = nil, classification: Classification = builtIn, reviewed: Bool = false
    ) -> ActivitySegment {
        var classification = classification
        classification.topic = topic
        return ActivitySegment(id: id, start: Fixture.now.addingTimeInterval(start), end: Fixture.now.addingTimeInterval(end),
                               bundleID: bundleID, appName: "App", domain: domain, classification: classification, reviewed: reviewed)
    }

    @Test("Uncertain: no area, built-in rule, fallback or low confidence – never reviewed or privacy zones")
    func uncertainty() {
        #expect(!TrainingInbox.isUncertain(Self.segment(1, from: 0, to: 60, classification: Self.certain)))
        #expect(TrainingInbox.isUncertain(Self.segment(1, from: 0, to: 60, classification: Self.builtIn)))
        var noArea = Self.certain
        noArea.areaID = nil
        #expect(TrainingInbox.isUncertain(Self.segment(1, from: 0, to: 60, classification: noArea)))
        var fallback = Self.certain
        fallback.source = .fallback
        #expect(TrainingInbox.isUncertain(Self.segment(1, from: 0, to: 60, classification: fallback)))
        var unsure = Self.certain
        unsure.source = .llm
        unsure.confidence = 0.5
        #expect(TrainingInbox.isUncertain(Self.segment(1, from: 0, to: 60, classification: unsure)))
        #expect(!TrainingInbox.isUncertain(Self.segment(1, from: 0, to: 60, classification: Self.builtIn, reviewed: true)))
        var zone = Self.builtIn
        zone.isPrivacyZone = true
        #expect(!TrainingInbox.isUncertain(Self.segment(1, from: 0, to: 60, classification: zone)))
    }

    @Test("Groups by app + domain + permanent topic, sorted by time, with the guess that has the most time")
    func grouping() {
        var other = Self.builtIn
        other.areaID = nil
        let segments = [
            Self.segment(1, from: 0, to: 100, topic: "Music theory"),
            Self.segment(2, from: 200, to: 400, topic: "Music theory", classification: other),
            Self.segment(3, from: 500, to: 2_000),
            Self.segment(4, from: 2_000, to: 2_050, topic: "music theory"),
            Self.segment(5, from: 3_000, to: 3_020, bundleID: "com.apple.Notes", domain: nil), // < 30 s
            Self.segment(6, from: 4_000, to: 5_000, bundleID: Fixture.Bundle.vsCode, domain: nil, classification: Self.certain),
        ]
        let summary = TrainingInbox.summary(of: segments, in: Self.range)
        #expect(summary.groups.map(\.segmentIDs) == [[3], [1, 2, 4]])
        let theory = summary.groups[1]
        #expect(theory.title == "Music theory")
        #expect(theory.total == 350)
        #expect(theory.representative.id == 2)
        #expect(theory.guess.areaID == nil) // 200 s without area beat 150 s in area 4
        #expect(summary.groups[0].title == "youtube.com")
        #expect(summary.totalTime == 100 + 200 + 1_500 + 50 + 20 + 1_000)
        #expect(summary.uncertainTime == 1_850)
        #expect(abs(summary.certainFraction - (1_020.0 / 2_870.0)) < 0.0001)
    }

    @Test("Durations are clipped to the period; privacy zones are neither listed nor counted")
    func clippingAndPrivacy() {
        var zone = Self.builtIn
        zone.isPrivacyZone = true
        let segments = [
            Self.segment(1, from: -500, to: 100),
            Self.segment(2, from: 200, to: 900, classification: zone),
        ]
        let summary = TrainingInbox.summary(of: segments, in: Self.range)
        #expect(summary.groups.first?.total == 100)
        #expect(summary.groups.first?.start == Fixture.now)
        #expect(summary.totalTime == 100)
        #expect(summary.certainFraction == 0)
        #expect(TrainingInbox.summary(of: [], in: Self.range).certainFraction == 1)
    }
}

@Suite("Training assignment")
struct TrainingAssignmentTests {
    static let settings = Fixture.settings
    static let agency = Area(id: 1, name: "Agency", colorHex: "#12806C", symbol: "briefcase", kind: .work,
                              productivity: .productive, createdAt: Fixture.now)
    static let hobbies = Area(id: 3, name: "Personal Hobbies", colorHex: "#F59E0B", symbol: "paintpalette", kind: .personal,
                              productivity: .neutral, createdAt: Fixture.now)
    static let consumption = Area(id: 4, name: Area.consumptionAreaName, colorHex: "#EF4444", symbol: "play.tv", kind: .personal,
                                  productivity: .distracting, createdAt: Fixture.now)
    static let youtube = Classification(categoryID: "entertainment", scope: .personal, areaID: 4, activityType: .consumption,
                                        confidence: 0.9, source: .builtInRule, topic: "Music theory", needsReview: true)
    static let fallback = Classification(categoryID: "research", scope: .work, projectName: "Other", organization: "Agency",
                                         activityType: .other, confidence: 0.4, source: .fallback, needsReview: true)

    static func assign(_ area: Area, project: Project? = nil, activity: ActivityType? = nil, base: Classification) -> Classification {
        RuleLearner.classification(assigning: area, project: project, activity: activity, base: base, settings: settings)
    }

    @Test("A work area: scope work, organization = area, entertainment becomes research")
    func workArea() {
        let project = Project(id: 2, name: "Acme", organization: "Agency", areaID: 1, createdAt: Fixture.now)
        let result = Self.assign(Self.agency, project: project, base: Self.youtube)
        #expect(result.areaID == 1)
        #expect(result.scope == .work)
        #expect(result.organization == "Agency")
        #expect(result.projectName == "Acme")
        #expect(result.categoryID == BuiltInCategory.research.id)
        #expect(result.activityType == .research)
        #expect(result.source == .manual)
        #expect(result.confidence == 1)
        #expect(!result.needsReview)
        #expect(result.stateOverride == nil)
        #expect(result.topic == "Music theory")

        let areaOnly = Self.assign(Self.agency, activity: .planning, base: Self.fallback)
        #expect(areaOnly.projectName == nil)
        #expect(areaOnly.activityType == .planning)
        #expect(areaOnly.categoryID == "research")
    }

    @Test("A click on the area never keeps a detected project: it goes to \"Other\", also in the learned rule")
    func areaClickMeansCatchAll() {
        let catchAll = Project(id: 9, name: "Other", organization: "Agency", areaID: 1, isCatchAll: true, createdAt: Fixture.now)
        var guess = Self.fallback
        guess.projectName = "Website Relaunch"
        guess.areaID = 1

        let clicked = RuleLearner.classification(assigning: Self.agency, project: catchAll, activity: nil, base: guess,
                                                 settings: Self.settings)
        #expect(clicked.projectName == "Other")
        #expect(clicked.areaID == 1)
        let withoutProject = RuleLearner.classification(assigning: Self.agency, project: nil, activity: nil, base: guess,
                                                        settings: Self.settings)
        #expect(withoutProject.projectName == nil)

        let segment = ActivitySegment(id: 1, start: Fixture.now, end: Fixture.now.addingTimeInterval(60),
                                      bundleID: Fixture.Bundle.safari, appName: "Safari", domain: "example.com", classification: guess)
        let rule = RuleLearner.rules(from: segment, features: nil, corrected: clicked, now: Fixture.now).first
        #expect(rule?.projectName == "Other")
        #expect(rule?.areaID == 1)
    }

    @Test("The word \"Other\" in a title is no project; other areas' catch-alls keep their exact name")
    func catchAllNotDetectedInTitles() {
        let matcher = KnownProjectMatcher(projects: [
            Project(id: 1, name: "Other", areaID: 1, isCatchAll: true, createdAt: Fixture.now),
            Project(id: 2, name: "Acme", areaID: 1, createdAt: Fixture.now),
        ])
        #expect(matcher.projectName(in: "Invoices and Other") == nil)
        #expect(matcher.project(forCalendarTitle: "Other besprechen") == nil)
        #expect(matcher.project(forHint: "other")?.id == 1)
        #expect(matcher.projectName(in: "Acme – Other") == "Acme")
    }

    @Test("Learnability hint: generic and distraction domains and browsers without domain learn no rule")
    func learnability() {
        func segment(_ bundleID: String, domain: String?) -> ActivitySegment {
            ActivitySegment(id: 1, start: Fixture.now, end: Fixture.now.addingTimeInterval(60), bundleID: bundleID,
                            appName: "App", domain: domain, classification: Self.youtube)
        }
        #expect(!RuleLearner.learnsRule(fromAreaAssignmentOf: segment(Fixture.Bundle.safari, domain: "youtube.com")))
        #expect(!RuleLearner.learnsRule(fromAreaAssignmentOf: segment(Fixture.Bundle.safari, domain: "wikipedia.org")))
        #expect(!RuleLearner.learnsRule(fromAreaAssignmentOf: segment(Fixture.Bundle.safari, domain: nil)))
        #expect(RuleLearner.learnsRule(fromAreaAssignmentOf: segment(Fixture.Bundle.safari, domain: "example.com")))
        #expect(RuleLearner.learnsRule(fromAreaAssignmentOf: segment(Fixture.Bundle.word, domain: nil)))
    }

    @Test("A private area: personal without organization; consumption areas get consumption")
    func privateAreas() {
        let guitar = Project(id: 7, name: "Guitar", areaID: 3, createdAt: Fixture.now)
        let hobby = Self.assign(Self.hobbies, project: guitar, activity: .learning, base: Self.youtube)
        #expect(hobby.areaID == 3)
        #expect(hobby.scope == .personal)
        #expect(hobby.organization == nil)
        #expect(hobby.projectName == "Guitar")
        #expect(hobby.activityType == .learning)

        // Without an explicit activity a consumption guess does not stay consumption in a non-distracting area.
        #expect(Self.assign(Self.hobbies, base: Self.youtube).activityType == .other)

        let consumed = Self.assign(Self.consumption, base: Self.fallback)
        #expect(consumed.areaID == 4)
        #expect(consumed.scope == .personal)
        #expect(consumed.projectName == nil)
        #expect(consumed.categoryID == BuiltInCategory.entertainment.id)
        #expect(consumed.activityType == .consumption)
    }

    @Test("The learned rule carries the area and the project of a private area")
    func learnsPrivateProject() throws {
        let features = Fixture.extractor().features(for: Fixture.chrome("https://www.gitarrenkurs.de/lektion/4", title: "Lektion 4"))
        let segment = ActivitySegment(id: 1, start: Fixture.now, end: Fixture.now.addingTimeInterval(600), bundleID: features.bundleID,
                                      appName: features.appName, domain: features.domain, classification: Self.fallback)
        let guitar = Project(id: 7, name: "Guitar", areaID: 3, createdAt: Fixture.now)
        let corrected = Self.assign(Self.hobbies, project: guitar, activity: .learning, base: Self.fallback)
        let rule = try #require(RuleLearner.rules(from: segment, features: features, corrected: corrected, now: Fixture.now).first)
        #expect(rule.areaID == 3)
        #expect(rule.projectName == "Guitar")
        #expect(rule.organization == nil)
        #expect(rule.scope == .personal)
        #expect(rule.activityType == .learning)
    }

    @Test("An explicit area is learned for apps with a built-in rule; generic domains still learn nothing")
    func learnsBuiltInApps() {
        let features = Fixture.extractor().features(for: Fixture.window(Fixture.Bundle.word, app: "Microsoft Word", title: "Dokument1"))
        let segment = ActivitySegment(id: 1, start: Fixture.now, end: Fixture.now.addingTimeInterval(600), bundleID: features.bundleID,
                                      appName: features.appName, domain: nil, classification: Self.fallback)
        let corrected = Self.assign(Self.agency, base: Self.fallback)
        let rules = RuleLearner.rules(from: segment, features: features, corrected: corrected, now: Fixture.now)
        #expect(rules.count == 1)
        #expect(rules.first?.areaID == 1)
        // The old verdict still skips the app.
        let verdict = RuleLearner.classification(for: .work, base: Self.fallback, settings: Self.settings)
        #expect(RuleLearner.rules(from: segment, features: features, corrected: verdict, now: Fixture.now).isEmpty)

        let youtube = Fixture.extractor().features(for: Fixture.chrome("https://www.youtube.com/watch?v=1", title: "Music theory"))
        let video = ActivitySegment(id: 2, start: Fixture.now, end: Fixture.now.addingTimeInterval(600), bundleID: youtube.bundleID,
                                    appName: youtube.appName, domain: youtube.domain, classification: Self.youtube)
        #expect(RuleLearner.rules(from: video, features: youtube, corrected: Self.assign(Self.hobbies, base: Self.youtube), now: Fixture.now).isEmpty)
    }
}
