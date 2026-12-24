import Foundation
import Testing
import TrackerCore
@testable import TrackerClassification

@Suite("RuleLearner")
struct RuleLearnerTests {
    static let settings = Fixture.settings
    static let fallback = Classification(categoryID: "research", scope: .work, projectName: "Other", organization: "Agency",
                                         activityType: .research, confidence: 0.4, source: .fallback, topic: "Search: x", needsReview: true)

    static func segment(_ features: ContextFeatures, classification: Classification = fallback) -> ActivitySegment {
        ActivitySegment(id: 9, start: Fixture.now.addingTimeInterval(-600), end: Fixture.now, bundleID: features.bundleID,
                        appName: features.appName, domain: features.domain, classification: classification)
    }

    static func browser(_ url: String, title: String = "Seite", profile: String? = nil) -> ContextFeatures {
        Fixture.extractor().features(for: Fixture.chrome(url, title: title, profile: profile))
    }

    static func learn(_ features: ContextFeatures, _ verdict: ReviewVerdict, base: Classification = fallback) -> [ClassificationRule] {
        let corrected = RuleLearner.classification(for: verdict, base: base, settings: settings)
        return RuleLearner.rules(from: segment(features, classification: base), features: features, corrected: corrected, now: Fixture.now)
    }

    @Test("Every verdict drops the stored area, so storage derives it from the new project/organization")
    func verdictResetsArea() {
        var base = Self.fallback
        base.areaID = 7
        for verdict in [ReviewVerdict.work, .distraction, .pause, .personal] {
            #expect(RuleLearner.classification(for: verdict, base: base, settings: Self.settings).areaID == nil)
        }
    }

    @Test("An explicitly chosen area is learned, also for private areas")
    func learnsArea() {
        let features = Self.browser("https://www.musiktheorie-kurs.de/lektion/3")
        var corrected = RuleLearner.classification(for: .personal, base: Self.fallback, settings: Self.settings)
        corrected.areaID = 3
        corrected.activityType = .learning
        let rules = RuleLearner.rules(from: Self.segment(features), features: features, corrected: corrected, now: Fixture.now)
        #expect(rules.count == 1)
        #expect(rules.first?.areaID == 3)
        #expect(rules.first?.scope == .personal)
        #expect(rules.first?.projectName == nil)

        var work = RuleLearner.classification(for: .work, base: Self.fallback, settings: Self.settings)
        work.areaID = 2
        work.activityType = .learning
        let workRules = RuleLearner.rules(from: Self.segment(features), features: features, corrected: work, now: Fixture.now)
        #expect(workRules.first?.areaID == 2)
        #expect(workRules.first?.activityType == .learning)
    }

    @Test("A folder hint moved to another area is learned even when the project stays")
    func learnsAreaForFolder() {
        let features = Fixture.extractor(projects: []).features(for: Fixture.window(Fixture.Bundle.vsCode, app: "Code", title: "a.ts — acme-web"))
        let base = Classification(categoryID: "coding", scope: .work, projectName: "acme-web", organization: "Agency", areaID: 1,
                                  activityType: .implementation, confidence: 0.9, source: .projectRule)
        var corrected = RuleLearner.classification(for: .work, base: base, settings: Self.settings)
        corrected.areaID = 2
        let rules = RuleLearner.rules(from: Self.segment(features, classification: base), features: features, corrected: corrected, now: Fixture.now)
        #expect(rules.first?.matcher == .projectHint("acme-web"))
        #expect(rules.first?.areaID == 2)
    }

    @Test("A normal site gets a domain rule")
    func domainRule() {
        let rules = Self.learn(Self.browser("https://www.client-shop.de/admin/orders"), .work)
        #expect(rules == [
            ClassificationRule(matcher: .domain("client-shop.de"), categoryID: "research", scope: .work, projectName: "Other",
                               organization: "Agency", activityType: .research, priority: 0, origin: .learned, createdAt: Fixture.now),
        ])
    }

    @Test("Profile-dependent corrections get a profile condition")
    func profileRule() {
        let rules = Self.learn(Self.browser("https://client-shop.de/", profile: "Agency"), .work)
        #expect(rules.count == 1)
        #expect(rules.first?.andMatcher == .browserProfile("Agency"))
        #expect(rules.first?.priority == RuleLearner.profileSpecificPriority)
    }

    @Test("Distractions are profile-independent and carry only category and scope")
    func distraction() {
        let rules = Self.learn(Self.browser("https://www.spiele-portal.de/", profile: "Agency"), .distraction)
        #expect(rules.count == 1)
        let rule = rules[0]
        #expect(rule.matcher == .domain("spiele-portal.de"))
        #expect(rule.andMatcher == nil)
        #expect(rule.categoryID == "entertainment")
        #expect(rule.scope == .personal)
        #expect(rule.projectName == nil && rule.organization == nil && rule.activityType == nil)
        #expect(rule.origin == .learned)
    }

    @Test("Pause and personal verdicts carry only category and scope")
    func pauseAndPersonal() {
        let pause = Self.learn(Self.browser("https://kochrezepte.example/", profile: "Agency"), .pause)
        #expect(pause.count == 1)
        #expect(pause.first?.scope == .personal && pause.first?.projectName == nil && pause.first?.organization == nil)
        let personal = Self.learn(Self.browser("https://kochrezepte.example/"), .personal)
        #expect(personal.first?.categoryID == "personal" && personal.first?.organization == nil)
    }

    @Test("A pause verdict is learned as distraction, so later visits become Distraction or Pause – never Personal")
    func pauseLearnsDistraction() {
        let site = Self.browser("https://www.spiegel.de/politik", title: "Nachrichten", profile: "Agency")
        let rules = Self.learn(site, .pause)
        #expect(rules.count == 1)
        let rule = rules[0]
        #expect(rule.matcher == .domain("spiegel.de"))
        #expect(rule.categoryID == BuiltInCategory.entertainment.id)
        #expect(rule.andMatcher == nil, "a pause site is a pause in every profile")
        #expect(rule.scope == .personal && rule.projectName == nil && rule.activityType == nil)

        var learned = rule
        learned.id = 5
        let next = Fixture.classify(Fixture.chrome("https://www.spiegel.de/wirtschaft", title: "Other page", profile: "Alex"), rules: [learned]).result
        #expect(next.classification.source == .learnedRule)
        #expect(next.classification.productivity == .distracting)
        #expect(next.classification.categoryID != BuiltInCategory.personal.id)
    }

    static let genericURLs = [
        "https://www.google.com/search?q=solar", "https://www.google.de/search?q=x", "https://www.youtube.com/watch?v=1",
        "https://youtu.be/1", "https://de.wikipedia.org/wiki/Solar", "http://localhost:3000/", "http://192.168.1.5/",
        "https://mail.google.com/mail/u/0/", "https://docs.google.com/document/d/1", "https://claude.ai/chat/1",
        "https://chatgpt.com/c/1", "https://github.com/apple/swift", "https://www.bing.com/search?q=x",
        "https://duckduckgo.com/?q=x", "https://www.reddit.com/r/swift", "https://www.netflix.com/browse",
    ]

    @Test("No rules for search engines, Google, YouTube, localhost and other generic sites", arguments: genericURLs)
    func genericSites(url: String) {
        for verdict in ReviewVerdict.allCases {
            #expect(Self.learn(Self.browser(url, profile: "Agency"), verdict).isEmpty, "\(verdict)")
        }
    }

    @Test("Folder hint corrected to another project → project-hint rule")
    func projectHintRule() {
        let features = Fixture.extractor(projects: []).features(for: Fixture.window(Fixture.Bundle.vsCode, app: "Code", title: "a.ts — acme-web"))
        let base = Classification(categoryID: "coding", scope: .work, projectName: "acme-web", organization: "Agency",
                                  activityType: .implementation, confidence: 0.9, source: .projectRule)
        var corrected = RuleLearner.classification(for: .work, base: base, settings: Self.settings)
        corrected.projectName = "Acme GmbH"
        corrected.organization = "Products"
        let rules = RuleLearner.rules(from: Self.segment(features, classification: base), features: features, corrected: corrected, now: Fixture.now)
        #expect(rules == [
            ClassificationRule(matcher: .projectHint("acme-web"), scope: .work, projectName: "Acme GmbH", organization: "Products",
                               origin: .learned, createdAt: Fixture.now),
        ])
    }

    @Test("Confirmed folder hint → no rule; folder marked personal → personal hint rule")
    func projectHintConfirmedOrPersonal() {
        let features = Fixture.extractor(projects: []).features(for: Fixture.window(Fixture.Bundle.vsCode, app: "Code", title: "a.ts — acme-web"))
        let base = Classification(categoryID: "coding", scope: .work, projectName: "acme-web", organization: "Agency",
                                  activityType: .implementation, confidence: 0.9, source: .projectRule)
        #expect(Self.learn(features, .work, base: base).isEmpty)

        let personal = Self.learn(features, .personal, base: base)
        #expect(personal.count == 1)
        #expect(personal.first?.matcher == .projectHint("acme-web"))
        #expect(personal.first?.scope == .personal)
        #expect(personal.first?.projectName == nil)
        #expect(personal.first?.categoryID == nil)
    }

    @Test("Unknown app without hint → bundle-ID rule without project")
    func unknownApp() {
        let features = Fixture.extractor().features(for: Fixture.window("com.example.Mystery", app: "Mystery", title: "Start"))
        let rules = Self.learn(features, .work)
        #expect(rules == [
            ClassificationRule(matcher: .bundleID("com.example.Mystery"), categoryID: "research", scope: .work, organization: "Agency",
                               activityType: .research, origin: .learned, createdAt: Fixture.now),
        ])
    }

    @Test("Apps with a built-in rule and hints from titles in other apps learn nothing")
    func conservative() {
        let word = Fixture.extractor().features(for: Fixture.window(Fixture.Bundle.word, app: "Microsoft Word", title: "Dokument1"))
        #expect(Self.learn(word, .personal).isEmpty)

        let mailWithKeyword = Fixture.extractor().features(for: Fixture.window("com.apple.mail", app: "Mail", title: "Re: Müller Bau Proposal"))
        #expect(mailWithKeyword.projectHint == "Müller Bau")
        let base = Classification(categoryID: "communication", scope: .work, projectName: "Müller Bau", confidence: 0.8, source: .projectRule)
        #expect(Self.learn(mailWithKeyword, .work, base: base).isEmpty)
    }

    @Test("Never from titles, search queries or e-mail addresses")
    func neverContent() {
        let secretTitle = "Secret topic quarterly figures"
        let secretQuery = "diagnose krankheit"
        let secretEmail = "privat.person@gmail.com"
        var samples: [ContextFeatures] = [
            Self.browser("https://www.client-shop.de/?q=\(secretQuery)", title: "\(secretTitle) - \(secretEmail)", profile: "Alex"),
            Self.browser("https://www.google.com/search?q=diagnose+krankheit", title: secretTitle),
            Fixture.extractor().features(for: Fixture.window("com.example.Mystery", app: "Mystery", title: "\(secretTitle) \(secretEmail)")),
            Fixture.extractor(projects: []).features(for: Fixture.window(Fixture.Bundle.vsCode, app: "Code", title: "\(secretTitle).md — acme-web")),
        ]
        samples[0].searchQuery = secretQuery

        for features in samples {
            for verdict in ReviewVerdict.allCases {
                var base = Self.fallback
                base.topic = secretTitle
                for rule in Self.learn(features, verdict, base: base) {
                    for matcher in [rule.matcher] + (rule.andMatcher.map { [$0] } ?? []) {
                        switch matcher {
                        case .titleKeyword, .accountEmail, .appName, .host: Issue.record("forbidden matcher \(matcher)")
                        case .bundleID, .domain, .projectHint, .browserProfile: break
                        }
                    }
                    let text = "\(rule.matcher) \(String(describing: rule.andMatcher)) \(rule.projectName ?? "") \(rule.organization ?? "") \(rule.categoryID ?? "")"
                    for secret in [secretTitle, secretQuery, secretEmail, "Geheimes", "krankheit", "gmail"] {
                        #expect(!text.localizedCaseInsensitiveContains(secret), "\(verdict): \(text)")
                    }
                }
            }
        }
    }

    @Test("Privacy-zone segments never produce rules")
    func privacyZone() {
        let features = ContextFeatures(bundleID: Fixture.Bundle.safari, appName: "Safari", isBrowser: true, host: "sparkasse.de", domain: "sparkasse.de")
        let base = PrivacyZoneKind.personalFinance.classification
        for verdict in ReviewVerdict.allCases {
            #expect(Self.learn(features, verdict, base: base).isEmpty)
        }
    }

    @Test("Without features (details expired) the segment's domain or bundle ID is used")
    func withoutFeatures() {
        let corrected = RuleLearner.classification(for: .distraction, base: Self.fallback, settings: Self.settings)
        let web = ActivitySegment(start: Fixture.now, end: Fixture.now, bundleID: Fixture.Bundle.chrome, appName: "Google Chrome",
                                  domain: "spiele-portal.de", classification: Self.fallback)
        #expect(RuleLearner.rules(from: web, features: nil, corrected: corrected, now: Fixture.now).first?.matcher == .domain("spiele-portal.de"))

        let app = ActivitySegment(start: Fixture.now, end: Fixture.now, bundleID: "com.example.Game", appName: "Game",
                                  domain: nil, classification: Self.fallback)
        #expect(RuleLearner.rules(from: app, features: nil, corrected: corrected, now: Fixture.now).first?.matcher == .bundleID("com.example.Game"))
    }

    @Test("A learned rule makes the engine decide without review or LLM")
    func roundTrip() {
        let window = Fixture.chrome("https://www.client-shop.de/admin", title: "Admin", profile: "Agency")
        let before = Fixture.classify(window)
        #expect(before.result.shouldAskLLM)

        let corrected = RuleLearner.classification(for: .work, base: before.result.classification, settings: Self.settings)
        var rules = RuleLearner.rules(from: Self.segment(before.features, classification: before.result.classification),
                                      features: before.features, corrected: corrected, now: Fixture.now)
        rules[0].id = 77
        let after = Fixture.classify(window, rules: rules).result
        #expect(!after.shouldAskLLM)
        #expect(!after.classification.needsReview)
        #expect(after.classification.source == .learnedRule)
        #expect(after.classification.scope == .work)
        #expect(after.classification.projectName == "Other")
        #expect(after.matchedRuleIDs == [77])
    }
}

@Suite("Review verdicts")
struct ReviewVerdictTests {
    static let settings = Fixture.settings
    static let base = Classification(categoryID: "research", scope: .personal, activityType: .research, confidence: 0.4,
                                     source: .fallback, topic: "Search: x", needsReview: true)

    @Test("Work: default organization, catch-all project, state override")
    func work() {
        let c = RuleLearner.classification(for: .work, base: Self.base, settings: Self.settings)
        #expect(c.scope == .work)
        #expect(c.organization == "Agency")
        #expect(c.projectName == "Other")
        #expect(c.categoryID == "research")
        #expect(c.stateOverride == .work)
        #expect(c.source == .manual && c.confidence == 1 && !c.needsReview)

        var products = Self.base
        products.scope = .work
        products.organization = "Products"
        #expect(RuleLearner.classification(for: .work, base: products, settings: Self.settings).projectName == "Products – General")

        var youtube = Self.base
        youtube.categoryID = "entertainment"
        let tutorial = RuleLearner.classification(for: .work, base: youtube, settings: Self.settings)
        #expect(tutorial.categoryID == "research" && tutorial.productivity != .distracting)
    }

    @Test("Distraction, pause and personal")
    func others() {
        let distraction = RuleLearner.classification(for: .distraction, base: Self.base, settings: Self.settings)
        #expect(distraction.categoryID == "entertainment" && distraction.scope == .personal && distraction.stateOverride == .distraction)
        #expect(distraction.projectName == nil && distraction.organization == nil)

        let pause = RuleLearner.classification(for: .pause, base: Self.base, settings: Self.settings)
        #expect(pause.stateOverride == .pause && pause.scope == .personal && pause.categoryID == "entertainment")
        #expect(pause.projectName == nil && pause.organization == nil)

        // An already distracting category is kept.
        var social = Self.base
        social.categoryID = "social"
        let socialPause = RuleLearner.classification(for: .pause, base: social, settings: Self.settings)
        #expect(socialPause.categoryID == "social")

        let personal = RuleLearner.classification(for: .personal, base: Self.base, settings: Self.settings)
        #expect(personal.categoryID == "personal" && personal.scope == .personal && personal.stateOverride == .personal)

        for verdict in ReviewVerdict.allCases {
            let c = RuleLearner.classification(for: verdict, base: Self.base, settings: Self.settings)
            #expect(c.source == .manual && c.confidence == 1 && !c.needsReview)
        }
    }
}
