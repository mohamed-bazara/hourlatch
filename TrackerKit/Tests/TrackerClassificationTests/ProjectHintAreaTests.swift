import Foundation
import Testing
import TrackerCore
@testable import TrackerClassification

/// Project detection from project hints (folders, domains, calendar keywords) and areas (docs/11).
@Suite("Project hints and areas")
struct ProjectHintAreaTests {
    static let areas: [Area] = Area.defaults(createdAt: Fixture.now).enumerated().map { index, area in
        var copy = area
        copy.id = Int64(index + 1) // Agency 1, Products 2, Personal Hobbies 3, Personal Media 4
        return copy
    }

    static let projects: [Project] = [
        Project(id: 10, name: "Website Relaunch", organization: "Agency", areaID: 1,
                folders: ["~/Clients/Relaunch", "relaunch-repo"], domains: ["https://www.client-relaunch.de/"],
                calendarKeywords: ["Relaunch Jour fixe"], createdAt: Fixture.now),
        Project(id: 11, name: "Relaunch Assets", areaID: 1, folders: ["~/Clients/Relaunch/Assets"], createdAt: Fixture.now),
        Project(id: 12, name: "Music theory", areaID: 3, keywords: ["harmonielehre"], domains: ["musik-kurs.example"],
                createdAt: Fixture.now),
        Project(id: 13, name: "Alt", areaID: 2, domains: ["alt.example"], isArchived: true, createdAt: Fixture.now),
    ]

    static func classify(_ window: WindowSnapshot, recent: RecentContext = Fixture.recent()) -> RuleResult {
        let features = Fixture.extractor(projects: projects).features(for: window)
        let engine = RuleEngine(settings: Fixture.settings, rules: [], projects: projects, areas: areas, now: Fixture.now)
        return engine.classify(features, window: window, recent: recent)
    }

    // MARK: Matcher

    @Test("Domains: subdomains match the registrable domain, scheme and www. are ignored, archived projects never")
    func domains() {
        let matcher = KnownProjectMatcher(projects: Self.projects)
        #expect(matcher.project(forHost: "client-relaunch.de")?.name == "Website Relaunch")
        #expect(matcher.project(forHost: "app.staging.client-relaunch.de")?.name == "Website Relaunch")
        #expect(matcher.project(forHost: "www.client-relaunch.de")?.name == "Website Relaunch")
        #expect(matcher.project(forHost: "client-relaunch.de.evil.com") == nil)
        #expect(matcher.project(forHost: "alt.example") == nil)
        #expect(matcher.project(forHost: nil) == nil)
    }

    @Test("A domain entry with a path matches only that path, never the whole host")
    func domainWithPath() {
        let projects = [
            Project(id: 20, name: "Agency Repos", areaID: 1, domains: ["https://github.com/Agency/"], createdAt: Fixture.now),
        ]
        let matcher = KnownProjectMatcher(projects: projects)
        #expect(matcher.project(forHost: "github.com", path: "/agency/website/pulls")?.name == "Agency Repos")
        #expect(matcher.project(forHost: "github.com", path: "/agency")?.name == "Agency Repos")
        #expect(matcher.project(forHost: "github.com", path: "/agency-old/x") == nil)
        #expect(matcher.project(forHost: "github.com", path: "/apple/swift") == nil)
        #expect(matcher.project(forHost: "github.com") == nil)
        #expect(KnownProjectMatcher.pathPrefix("client.com/") == nil)

        let engine = RuleEngine(settings: Fixture.settings, rules: [], projects: projects, areas: Self.areas, now: Fixture.now)
        func classify(_ url: String) -> RuleResult {
            let window = Fixture.safari(url, title: "GitHub")
            return engine.classify(Fixture.extractor(projects: projects).features(for: window), window: window, recent: Fixture.recent())
        }
        #expect(classify("https://github.com/agency/website").classification.projectName == "Agency Repos")
        let other = classify("https://github.com/apple/swift")
        #expect(other.classification.projectName != "Agency Repos")
        #expect(other.shouldAskLLM)
    }

    @Test("Calendar titles match calendar keywords and project names as whole words")
    func calendar() {
        let matcher = KnownProjectMatcher(projects: Self.projects)
        #expect(matcher.project(forCalendarTitle: "relaunch jour fixe (KW 50)")?.name == "Website Relaunch")
        #expect(matcher.project(forCalendarTitle: "Music theory Kurs")?.name == "Music theory")
        #expect(matcher.project(forCalendarTitle: "Teammeeting") == nil)
        #expect(matcher.project(forCalendarTitle: nil) == nil)
    }

    @Test("Folder names (not paths) canonicalize folder hints")
    func folderNames() {
        let matcher = KnownProjectMatcher(projects: Self.projects)
        #expect(matcher.project(forHint: "Relaunch-Repo")?.name == "Website Relaunch")
    }

    @Test("Folder paths: prefix match on whole components, the deepest folder wins")
    func folderPaths() {
        let resolver = PathProjectResolver(
            projectRoots: [], homeDirectory: Fixture.home,
            projectFolders: [("~/Clients/Relaunch", "Website Relaunch"), ("/Users/test/Clients/Relaunch/Assets", "Relaunch Assets")],
            fileExists: { _ in false }
        )
        #expect(resolver.folderProject(forPath: "/Users/test/Clients/Relaunch/src/app.ts") == "Website Relaunch")
        #expect(resolver.folderProject(forPath: "/Users/test/Clients/Relaunch") == "Website Relaunch")
        #expect(resolver.folderProject(forPath: "/Users/test/Clients/Relaunch/Assets/logo.svg") == "Relaunch Assets")
        #expect(resolver.folderProject(forPath: "/Users/test/Clients/RelaunchOld/a.txt") == nil)
        #expect(PathProjectResolver.isPath("~/x") && PathProjectResolver.isPath("/x") && !PathProjectResolver.isPath("x"))
    }

    @Test("Keywords and names as a folder of the document path; the file name and partial names do not count")
    func pathKeywords() {
        let extractor = Fixture.extractor(settings: TrackerSettings(), projects: Fixture.projects)
        func hint(_ path: String) -> String? {
            extractor.features(for: Fixture.window(Fixture.Bundle.word, app: "Microsoft Word", title: "Document", path: path)).projectHint
        }
        #expect(hint("/Users/test/Documents/Clients/mbau/proposal.docx") == "Müller Bau")
        #expect(hint("/Users/test/Documents/Clients/Müller Bau/2026/proposal.docx") == "Müller Bau")
        #expect(hint("/Users/test/Documents/Clients/mbau-alt/proposal.docx") == nil)
        #expect(hint("/Users/test/Documents/Clients/mbau.docx") == nil)
        #expect(hint("/Users/test/Documents/Altkunde/brief.docx") == nil) // archived
    }

    // MARK: Engine

    @Test("A document in a project folder: the project and its area decide, no LLM")
    func folderInEngine() {
        let window = Fixture.window(Fixture.Bundle.vsCode, app: "Code", title: "app.ts — Relaunch",
                                    path: "/Users/test/Clients/Relaunch/src/app.ts")
        let result = Self.classify(window)
        #expect(result.classification.projectName == "Website Relaunch")
        #expect(result.classification.areaID == 1)
        #expect(result.classification.source == .projectRule)
        #expect(!result.shouldAskLLM)
    }

    @Test("A project domain decides project and area")
    func domainInEngine() {
        let result = Self.classify(Fixture.safari("https://cms.client-relaunch.de/pages", title: "Sites"))
        #expect(result.classification.projectName == "Website Relaunch")
        #expect(result.classification.areaID == 1)
        #expect(result.classification.scope == .work)
        #expect(!result.shouldAskLLM)
    }

    @Test("Calendar keywords only count in a meeting")
    func calendarInEngine() {
        var recent = Fixture.recent()
        recent.calendarEventTitle = "Relaunch Jour fixe"
        let zoom = Self.classify(Fixture.window("us.zoom.xos", app: "zoom.us", title: "Zoom Meeting"), recent: recent)
        #expect(zoom.classification.projectName == "Website Relaunch")
        #expect(zoom.classification.areaID == 1)
        #expect(zoom.classification.activityType == .meeting)
        #expect(!zoom.shouldAskLLM)

        let slack = Self.classify(Fixture.window("com.tinyspeck.slackmacgap", app: "Slack", title: "general"), recent: recent)
        #expect(slack.classification.projectName != "Website Relaunch")
    }

    @Test("A project keyword in the title gives the project's (private) area")
    func keywordArea() {
        let result = Self.classify(Fixture.safari("https://notes.example.org/", title: "Harmonielehre Kapitel 3"))
        #expect(result.classification.projectName == "Music theory")
        #expect(result.classification.areaID == 3)
        #expect(result.classification.scope == .personal)
        #expect(result.classification.source == .projectRule)
        #expect(result.classification.organization == nil)
        #expect(!result.shouldAskLLM)

        // Also in a private browser profile.
        let privateProfile = Self.classify(Fixture.chrome("https://notes.example.org/", title: "Harmonielehre", profile: "Alex"))
        #expect(privateProfile.classification.projectName == "Music theory")
        #expect(privateProfile.classification.scope == .personal)

        // And in a work profile: still private, no work organization.
        let workProfile = Self.classify(Fixture.chrome("https://notes.example.org/", title: "Harmonielehre", profile: "Agency"))
        #expect(workProfile.classification.projectName == "Music theory")
        #expect(workProfile.classification.scope == .personal)
        #expect(workProfile.classification.organization == nil)
    }

    @Test("A private project's domain gives the private area and no work organization")
    func privateDomain() {
        let result = Self.classify(Fixture.safari("https://musik-kurs.example/lektion/4", title: "Lektion 4"))
        #expect(result.classification.projectName == "Music theory")
        #expect(result.classification.areaID == 3)
        #expect(result.classification.scope == .personal)
        #expect(result.classification.organization == nil)
    }

    @Test("Merging into a work profile: the AI keeps the profile's work scope, organization and collective project")
    func mergeWorkProfile() {
        let window = Fixture.chrome("https://mail.google.com/mail/u/0/#inbox", title: "Posteingang", profile: "Agency")
        let features = Fixture.extractor(projects: Self.projects).features(for: window)
        let engine = RuleEngine(settings: Fixture.settings, rules: [], projects: Self.projects, areas: Self.areas, now: Fixture.now)
        let result = engine.classify(features, window: window, recent: Fixture.recent())
        let rules = result.classification
        #expect(rules.source == .contextRule)
        #expect(result.shouldAskLLM)
        #expect(rules.projectName == "Agency – General")

        // A private answer does not overturn the work profile.
        let personal = Classification(categoryID: "communication", scope: .personal, activityType: .communication,
                                      confidence: 0.8, source: .llm)
        let mergedPersonal = engine.merging(llmAnswer: personal, into: rules, features: features)
        #expect(mergedPersonal.scope == .work)
        #expect(mergedPersonal.organization == "Agency")
        #expect(mergedPersonal.projectName == "Agency – General")
        #expect(mergedPersonal.needsReview)

        // A work answer without a real project keeps the collective project, but adds activity and category.
        let catchAll = Classification(categoryID: "planning", scope: .work, projectName: "Other", organization: "Agency",
                                      activityType: .planning, confidence: 0.8, source: .llm)
        let mergedCatchAll = engine.merging(llmAnswer: catchAll, into: rules, features: features)
        #expect(mergedCatchAll.projectName == "Agency – General")
        #expect(mergedCatchAll.organization == "Agency")
        #expect(mergedCatchAll.activityType == .planning)
        #expect(mergedCatchAll.categoryID == "planning")

        // A real work project from the AI is used.
        let project = Classification(categoryID: "communication", scope: .work, projectName: "Website Relaunch",
                                     organization: "Agency", areaID: 1, activityType: .communication,
                                     confidence: 0.8, source: .llm)
        let mergedProject = engine.merging(llmAnswer: project, into: rules, features: features)
        #expect(mergedProject.projectName == "Website Relaunch")
        #expect(mergedProject.areaID == 1)
    }

    @Test("Merging: an AI distraction never inherits a work area, also with a renamed consumption area")
    func mergeDistractionNotWork() {
        var areas = Self.areas
        areas[3].name = "Streaming"
        let window = Fixture.chrome("https://unbekannt.example/", title: "Seite", profile: "Agency")
        let features = Fixture.extractor(projects: Self.projects).features(for: window)
        let engine = RuleEngine(settings: Fixture.settings, rules: [], projects: Self.projects, areas: areas, now: Fixture.now)
        var rules = engine.classify(features, window: window, recent: Fixture.recent()).classification
        rules.areaID = 1 // catch-all project in the Agency area
        let answer = Classification(categoryID: "entertainment", scope: .personal, activityType: .consumption,
                                    confidence: 0.9, source: .llm)
        #expect(engine.merging(llmAnswer: answer, into: rules, features: features).areaID == 4)
    }

    @Test("Merging in a meeting: the AI's project is not reused for a generic meeting window")
    func mergeMeetingDropsProject() {
        let window = Fixture.window("us.zoom.xos", app: "zoom.us", title: "Zoom Meeting")
        let features = Fixture.extractor(projects: Self.projects).features(for: window)
        let engine = RuleEngine(settings: Fixture.settings, rules: [], projects: Self.projects, areas: Self.areas, now: Fixture.now)
        let rules = engine.classify(features, window: window, recent: Fixture.recent()).classification
        #expect(rules.categoryID == "meetings")
        #expect(rules.projectName == nil)
        let answer = Classification(categoryID: "meetings", scope: .work, projectName: "Website Relaunch", organization: "Agency",
                                    areaID: 1, activityType: .meeting, confidence: 0.8, source: .llm)
        let merged = engine.merging(llmAnswer: answer, into: rules, features: features)
        #expect(merged.projectName == nil)
        #expect(merged.areaID == nil)
        #expect(merged.scope == .work)
    }

    @Test("Entertainment and social media go to Personal Media with activity consumption, and still ask the AI")
    func consumption() {
        let youtube = Self.classify(Fixture.safari("https://www.youtube.com/watch?v=1", title: "Video - YouTube"))
        #expect(youtube.classification.areaID == 4)
        #expect(youtube.classification.activityType == .consumption)
        #expect(youtube.shouldAskLLM)

        let instagram = Self.classify(Fixture.safari("https://www.instagram.com/", title: "Instagram"))
        #expect(instagram.classification.areaID == 4)
    }

    @Test("Without a Personal Media area, entertainment has no area")
    func consumptionWithoutArea() {
        let window = Fixture.safari("https://www.youtube.com/watch?v=1", title: "Video - YouTube")
        let features = Fixture.extractor().features(for: window)
        let engine = RuleEngine(settings: Fixture.settings, rules: [], projects: Fixture.projects, areas: [], now: Fixture.now)
        #expect(engine.classify(features, window: window, recent: Fixture.recent()).classification.areaID == nil)
    }

    @Test("A user rule with an area sets the area and is personal (no LLM)")
    func ruleArea() {
        var rule = Fixture.rule(id: 7, .domain("youtube.com"), origin: .user, category: "research", scope: .personal)
        rule.areaID = 3
        let window = Fixture.safari("https://www.youtube.com/watch?v=1", title: "Video - YouTube")
        let features = Fixture.extractor().features(for: window)
        let engine = RuleEngine(settings: Fixture.settings, rules: [rule], projects: Self.projects, areas: Self.areas, now: Fixture.now)
        let result = engine.classify(features, window: window, recent: Fixture.recent())
        #expect(result.classification.areaID == 3)
        #expect(result.classification.source == .userRule)
        #expect(!result.shouldAskLLM)
    }

    @Test("Merging: an AI distraction without area keeps the rules' area, other answers stay unchanged")
    func mergeKeepsConsumptionArea() {
        let window = Fixture.safari("https://www.youtube.com/watch?v=1", title: "Video - YouTube")
        let features = Fixture.extractor(projects: Self.projects).features(for: window)
        let engine = RuleEngine(settings: Fixture.settings, rules: [], projects: Self.projects, areas: Self.areas, now: Fixture.now)
        let rules = engine.classify(features, window: window, recent: Fixture.recent()).classification
        var answer = Classification(categoryID: "entertainment", scope: .personal, activityType: .consumption,
                                    confidence: 0.9, source: .llm)
        #expect(engine.merging(llmAnswer: answer, into: rules, features: features).areaID == 4)
        answer.areaID = 3
        #expect(engine.merging(llmAnswer: answer, into: rules, features: features).areaID == 3)
        let work = Classification(categoryID: "research", scope: .work, activityType: .research, confidence: 0.9, source: .llm)
        #expect(engine.merging(llmAnswer: work, into: rules, features: features).areaID == nil)
    }

    @Test("Merging a cached answer: a renamed or moved project brings its current name and area")
    func mergeCanonicalizesCachedProject() {
        // "Website Relaunch" was "relaunch-repo" (old name kept as folder hint) and moved to Products.
        var moved = Self.projects
        moved[0].areaID = 2
        moved[0].organization = "Products"
        let window = Fixture.safari("https://chatgpt.com/c/1", title: "ChatGPT")
        let features = Fixture.extractor(projects: moved).features(for: window)
        let engine = RuleEngine(settings: Fixture.settings, rules: [], projects: moved, areas: Self.areas, now: Fixture.now)
        let rules = engine.classify(features, window: window, recent: Fixture.recent()).classification
        let cached = Classification(categoryID: "coding", scope: .work, projectName: "relaunch-repo", organization: "Agency",
                                    areaID: 1, activityType: .implementation, confidence: 0.9, source: .llm)
        let merged = engine.merging(llmAnswer: cached, into: rules, features: features)
        #expect(merged.projectName == "Website Relaunch")
        #expect(merged.areaID == 2)
        #expect(merged.organization == "Products")

        // Moved to a private area: private, no work organization.
        moved[0].areaID = 3
        let hobby = RuleEngine(settings: Fixture.settings, rules: [], projects: moved, areas: Self.areas, now: Fixture.now)
        let private_ = hobby.merging(llmAnswer: cached, into: rules, features: features)
        #expect(private_.areaID == 3)
        #expect(private_.scope == .personal)
        #expect(private_.organization == nil)

        // Unknown names and the shared catch-all project stay as they are.
        var unknown = cached
        unknown.projectName = "New Project"
        #expect(engine.merging(llmAnswer: unknown, into: rules, features: features).areaID == 1)
        var catchAll = cached
        catchAll.projectName = "Other"
        #expect(engine.merging(llmAnswer: catchAll, into: rules, features: features).areaID == 1)
    }

    @Test("An archived area receives no new time, neither from rules nor from AI answers")
    func archivedAreaGetsNoTime() {
        var areas = Self.areas
        areas[0].isArchived = true
        let window = Fixture.safari("https://www.client-relaunch.de/start", title: "Start")
        let features = Fixture.extractor(projects: Self.projects).features(for: window)
        let engine = RuleEngine(settings: Fixture.settings, rules: [], projects: Self.projects, areas: areas, now: Fixture.now)
        let result = engine.classify(features, window: window, recent: Fixture.recent())
        #expect(result.classification.projectName == "Website Relaunch")
        #expect(result.classification.areaID == nil)

        let other = Fixture.safari("https://chatgpt.com/c/1", title: "ChatGPT")
        let otherFeatures = Fixture.extractor(projects: Self.projects).features(for: other)
        let rules = engine.classify(otherFeatures, window: other, recent: Fixture.recent()).classification
        let answer = Classification(categoryID: "coding", scope: .work, projectName: "Website Relaunch", organization: "Agency",
                                    areaID: 1, activityType: .implementation, confidence: 0.9, source: .llm)
        #expect(engine.merging(llmAnswer: answer, into: rules, features: otherFeatures).areaID == nil)
    }

    @Test("A project match beats the area of an app-wide learned or user rule without project")
    func projectAreaBeatsAppRule() {
        func engine(_ rule: ClassificationRule) -> RuleEngine {
            RuleEngine(settings: Fixture.settings, rules: [rule], projects: Self.projects, areas: Self.areas, now: Fixture.now)
        }
        // "Word → Products" learned in Train; a document in the Relaunch folder belongs to Agency.
        let wordRule = ClassificationRule(matcher: .bundleID(Fixture.Bundle.word), categoryID: "documents", scope: .work,
                                          organization: "Products", areaID: 2, priority: 0, origin: .learned, createdAt: Fixture.now)
        let word = Fixture.window(Fixture.Bundle.word, app: "Microsoft Word", title: "Proposal.docx",
                                  path: Fixture.home + "/Clients/Relaunch/Proposal.docx")
        let wordResult = engine(wordRule).classify(Fixture.extractor(projects: Self.projects).features(for: word), window: word,
                                                   recent: Fixture.recent()).classification
        #expect(wordResult.projectName == "Website Relaunch")
        #expect(wordResult.areaID == 1)
        #expect(wordResult.organization == "Agency")
        #expect(wordResult.scope == .work)

        // "Safari → Agency" (user rule); a page of a private project's domain becomes private.
        let safariRule = ClassificationRule(matcher: .bundleID(Fixture.Bundle.safari), scope: .work, organization: "Agency",
                                            areaID: 1, priority: 0, origin: .user, createdAt: Fixture.now)
        let page = Fixture.safari("https://musik-kurs.example/lektion", title: "Lektion")
        let pageResult = engine(safariRule).classify(Fixture.extractor(projects: Self.projects).features(for: page), window: page,
                                                     recent: Fixture.recent()).classification
        #expect(pageResult.projectName == "Music theory")
        #expect(pageResult.areaID == 3)
        #expect(pageResult.organization == nil)
        #expect(pageResult.scope == .personal)

        // A rule that names a project keeps its area.
        let projectRule = ClassificationRule(matcher: .bundleID(Fixture.Bundle.word), scope: .work, projectName: "Alt",
                                             areaID: 2, priority: 0, origin: .user, createdAt: Fixture.now)
        let kept = engine(projectRule).classify(Fixture.extractor(projects: Self.projects).features(for: word), window: word,
                                                recent: Fixture.recent()).classification
        #expect(kept.projectName == "Alt")
        #expect(kept.areaID == 2)
    }

    @Test("A folder or domain rule that chose another area keeps it against a matching project")
    func specificRuleAreaBeatsProject() throws {
        func engine(_ rule: ClassificationRule) -> RuleEngine {
            RuleEngine(settings: Fixture.settings, rules: [rule], projects: Self.projects, areas: Self.areas, now: Fixture.now)
        }
        let extractor = Fixture.extractor(projects: Self.projects)

        // "Area only: Products" trained for the Relaunch folder; the folder belongs to the Agency project.
        let word = Fixture.window(Fixture.Bundle.word, app: "Microsoft Word", title: "Proposal.docx",
                                  path: Fixture.home + "/Clients/Relaunch/Proposal.docx")
        let wordFeatures = extractor.features(for: word)
        let hint = try #require(wordFeatures.projectHint)
        let folderRule = ClassificationRule(matcher: .projectHint(hint), scope: .work, organization: "Products", areaID: 2,
                                            priority: 0, origin: .learned, createdAt: Fixture.now)
        let folder = engine(folderRule).classify(wordFeatures, window: word, recent: Fixture.recent()).classification
        #expect(folder.areaID == 2)
        #expect(folder.projectName != "Website Relaunch")
        #expect(folder.organization == "Products")
        #expect(folder.source == .learnedRule)

        // An unconfigured folder (project without area) keeps both the rule's area and the folder project.
        let other = Fixture.window(Fixture.Bundle.word, app: "Microsoft Word", title: "Plan.docx",
                                   path: Fixture.home + "/Documents/Agency/ClientPortal/Plan.docx")
        let otherFeatures = extractor.features(for: other)
        let otherHint = try #require(otherFeatures.projectHint)
        let otherRule = ClassificationRule(matcher: .projectHint(otherHint), scope: .work, organization: "Products", areaID: 2,
                                           priority: 0, origin: .learned, createdAt: Fixture.now)
        let unconfigured = engine(otherRule).classify(otherFeatures, window: other, recent: Fixture.recent()).classification
        #expect(unconfigured.areaID == 2)
        #expect(unconfigured.projectName == otherHint)

        // An area-only domain rule ("Agency") against a private project listing the same domain.
        let page = Fixture.safari("https://musik-kurs.example/lektion", title: "Lektion")
        let pageFeatures = extractor.features(for: page)
        let domainRule = ClassificationRule(matcher: .domain("musik-kurs.example"), scope: .work, organization: "Agency",
                                            areaID: 1, priority: 0, origin: .learned, createdAt: Fixture.now)
        let domain = engine(domainRule).classify(pageFeatures, window: page, recent: Fixture.recent()).classification
        #expect(domain.areaID == 1)
        #expect(domain.projectName != "Music theory")
        #expect(domain.scope == .work)

        // Same area: the project still applies (e.g. a domain added to a project later).
        let client = Fixture.safari("https://www.client-relaunch.de/kontakt", title: "Kontakt")
        let sameAreaRule = ClassificationRule(matcher: .domain("client-relaunch.de"), scope: .work, organization: "Agency",
                                              areaID: 1, priority: 0, origin: .learned, createdAt: Fixture.now)
        let same = engine(sameAreaRule).classify(extractor.features(for: client), window: client, recent: Fixture.recent())
            .classification
        #expect(same.areaID == 1)
        #expect(same.projectName == "Website Relaunch")
    }
}
