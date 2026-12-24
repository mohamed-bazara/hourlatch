import Foundation
import Testing
import TrackerCore
@testable import TrackerClassification

@Suite("Rule matching")
struct RuleMatchingTests {
    static let features = ContextFeatures(
        bundleID: "com.google.Chrome",
        appName: "Google Chrome",
        isBrowser: true,
        host: "mail.google.com",
        domain: "google.com",
        projectHint: "Client Müller",
        accountEmail: "fixture@products.com",
        browserProfile: "Agency (Work)",
        normalizedTitle: "Proposal Solarpark - Gmail"
    )

    static let cases: [Case<RuleMatcher, Bool>] = [
        Case(.bundleID("COM.GOOGLE.CHROME"), true, "bundle ID, case-insensitive"),
        Case(.bundleID("com.google"), false, "bundle ID is exact"),
        Case(.appName("google chrome"), true, "app name"),
        Case(.domain("google.com"), true, "domain matches subdomain host"),
        Case(.domain("mail.google.com"), true, "domain equal to host"),
        Case(.domain("WWW.Google.com"), true, "domain with www"),
        Case(.domain("oogle.com"), false, "no look-alikes"),
        Case(.host("mail.google.com"), true, "exact host"),
        Case(.host("google.com"), false, "host is exact"),
        Case(.projectHint("client muller"), true, "hint, case/diacritic-insensitive"),
        Case(.projectHint("Client"), false, "hint is exact"),
        Case(.titleKeyword("solarpark"), true, "title keyword substring"),
        Case(.browserProfile("agency"), true, "profile substring"),
        Case(.accountEmail("Fixture@Products.com"), true, "exact e-mail"),
        Case(.accountEmail("@products.com"), true, "e-mail domain"),
        Case(.accountEmail("@agency.de"), false, "other e-mail domain"),
        Case(.titleKeyword(""), false, "empty never matches"),
        Case(.browserProfile("  "), false, "blank never matches"),
        Case(.domain(""), false, "empty domain never matches"),
    ]

    @Test("Matchers", arguments: cases)
    func matcher(_ row: Case<RuleMatcher, Bool>) {
        #expect(row.input.matches(Self.features) == row.expected)
    }

    @Test("Rules need both conditions")
    func andMatcher() {
        let rule = Fixture.rule(id: 1, .domain("google.com"), and: .browserProfile("Alex"), origin: .user)
        #expect(!rule.matches(Self.features))
        var other = Self.features
        other.browserProfile = "Alex"
        #expect(rule.matches(other))
    }

    @Test("Localhost rules match by domain")
    func localhostDomain() {
        let features = ContextFeatures(bundleID: "com.apple.Safari", appName: "Safari", isBrowser: true,
                                       host: "127.0.0.1", domain: "localhost", isLocalhost: true)
        #expect(RuleMatcher.domain("localhost").matches(features))
    }
}

@Suite("Built-in rules")
struct BuiltInRulesTests {
    static let rules = BuiltInRules.all(createdAt: Fixture.now)

    @Test("All built-in rules are well-formed")
    func wellFormed() {
        let categoryIDs = Set(BuiltInCategory.all.map(\.id))
        #expect(Self.rules.count > 80)
        for rule in Self.rules {
            #expect(rule.origin == .builtIn)
            #expect(rule.id == nil)
            #expect(rule.createdAt == Fixture.now)
            #expect(rule.categoryID.map(categoryIDs.contains) == true, "\(rule.matcher)")
        }
        let matchers = Self.rules.map(\.matcher)
        #expect(Set(matchers).count == matchers.count, "duplicate matchers")
    }

    static let expectations: [Case<RuleMatcher, String>] = [
        Case(.bundleID("com.microsoft.VSCode"), "coding"),
        Case(.bundleID("com.todesktop.230313mzl4w4u92"), "coding"),
        Case(.bundleID("com.apple.dt.Xcode"), "coding"),
        Case(.bundleID("dev.kdrag0n.MacVirt"), "coding"),
        Case(.bundleID("com.anthropic.claudefordesktop"), "ai"),
        Case(.bundleID("com.openai.codex"), "ai"),
        Case(.bundleID("ai.perplexity.macv3"), "ai"),
        Case(.bundleID("com.google.GeminiMacOS"), "ai"),
        Case(.bundleID("us.zoom.xos"), "meetings"),
        Case(.bundleID("com.tinyspeck.slackmacgap"), "communication"),
        Case(.bundleID("com.apple.mail"), "communication"),
        Case(.bundleID("net.whatsapp.WhatsApp"), "personal"),
        Case(.appName("Headspace"), "personal"),
        Case(.bundleID("notion.id"), "planning"),
        Case(.bundleID("com.cron.electron"), "planning"),
        Case(.bundleID("com.apple.iCal"), "planning"),
        Case(.bundleID("com.gingerlabs.notability.desktop"), "planning"),
        Case(.bundleID("com.microsoft.Powerpoint"), "documents"),
        Case(.bundleID("com.google.drivefs.shortcuts.sheets"), "documents"),
        Case(.bundleID("com.coteditor.CotEditor"), "documents"),
        Case(.bundleID("com.figma.Desktop"), "design"),
        Case(.appName("CapCut"), "design"),
        Case(.bundleID("com.apple.finder"), "system"),
        Case(.bundleID("io.rize"), "system"),
        Case(.bundleID("com.mohamedbazara.PrivacyTimeTracker"), "system"),
        Case(.bundleID("com.withopal.opalmacos"), "system"),
        Case(.bundleID("com.spotify.client"), "entertainment"),
        Case(.domain("youtube.com"), "entertainment"),
        Case(.domain("youtu.be"), "entertainment"),
        Case(.host("music.youtube.com"), "entertainment"),
        Case(.host("open.spotify.com"), "entertainment"),
        Case(.domain("netflix.com"), "entertainment"),
        Case(.domain("reddit.com"), "social"),
        Case(.domain("x.com"), "social"),
        Case(.domain("github.com"), "coding"),
        Case(.host("developer.apple.com"), "coding"),
        Case(.domain("localhost"), "coding"),
        Case(.domain("claude.ai"), "ai"),
        Case(.host("gemini.google.com"), "ai"),
        Case(.host("meet.google.com"), "meetings"),
        Case(.host("mail.google.com"), "communication"),
        Case(.domain("linkedin.com"), "communication"),
        Case(.host("keep.google.com"), "planning"),
        Case(.host("docs.google.com"), "documents"),
        Case(.domain("canva.com"), "design"),
        Case(.domain("wikipedia.org"), "research"),
        Case(.domain("google.com"), "research"),
        Case(.domain("finom.co"), "finance"),
    ]

    @Test("Default categories for the apps and sites in docs/06", arguments: expectations)
    func category(_ row: Case<RuleMatcher, String>) {
        let rule = Self.rules.first { $0.matcher == row.input }
        #expect(rule?.categoryID == row.expected)
    }

    @Test("Meetings get activity type meeting, distractions are personal")
    func extras() {
        #expect(Self.rules.first { $0.matcher == .bundleID("us.zoom.xos") }?.activityType == .meeting)
        #expect(Self.rules.first { $0.matcher == .domain("youtube.com") }?.scope == .personal)
        #expect(Self.rules.first { $0.matcher == .appName("Finom") }?.scope == .work)
    }
}

@Suite("Recent context")
struct RecentContextTests {
    static let coding = Classification(categoryID: "coding", scope: .work, projectName: "Acme", organization: "Products",
                                       confidence: 0.9, source: .projectRule)

    @Test("Coding with a project hint updates the last code project")
    func codeProject() {
        var recent = RecentContext(now: Fixture.now)
        let features = ContextFeatures(bundleID: Fixture.Bundle.vsCode, appName: "Code", projectHint: "acme-shop")
        recent.note(features: features, classification: Self.coding, at: Fixture.now)
        #expect(recent.lastCodeProject == RecentContext.CodeProject(name: "Acme", at: Fixture.now))
        #expect(recent.lastWorkOrganization == "Products")

        recent.now = Fixture.now.addingTimeInterval(29 * 60)
        #expect(recent.codeProject(within: 30 * 60)?.name == "Acme")
        recent.now = Fixture.now.addingTimeInterval(31 * 60)
        #expect(recent.codeProject(within: 30 * 60) == nil)
    }

    @Test("Localhost and non-coding contexts do not refresh the code project")
    func noSelfRefresh() {
        var recent = RecentContext(now: Fixture.now)
        let localhost = ContextFeatures(bundleID: Fixture.Bundle.chrome, appName: "Chrome", isBrowser: true, host: "localhost",
                                        domain: "localhost", isLocalhost: true, projectHint: "Acme")
        recent.note(features: localhost, classification: Self.coding, at: Fixture.now)
        #expect(recent.lastCodeProject == nil)

        var docs = Self.coding
        docs.categoryID = "documents"
        recent.note(features: ContextFeatures(bundleID: Fixture.Bundle.word, appName: "Word", projectHint: "Acme"), classification: docs, at: Fixture.now)
        #expect(recent.lastCodeProject == nil)

        var privacy = Self.coding
        privacy.isPrivacyZone = true
        recent.note(features: ContextFeatures(bundleID: "x", appName: "x", projectHint: "Acme"), classification: privacy, at: Fixture.now)
        #expect(recent.lastCodeProject == nil)
    }

    @Test("Background signals can set the code project, but never move it back in time")
    func noteCodeProject() {
        var recent = RecentContext(now: Fixture.now)
        recent.noteCodeProject("acme", at: Fixture.now)
        recent.noteCodeProject("older", at: Fixture.now.addingTimeInterval(-60))
        #expect(recent.lastCodeProject?.name == "acme")
        recent.noteCodeProject("  ", at: Fixture.now.addingTimeInterval(60))
        #expect(recent.lastCodeProject?.name == "acme")
    }
}
