import Foundation
import Testing
import TrackerCore
@testable import TrackerClassification

@Suite("RuleEngine – privacy zones")
struct RuleEnginePrivacyTests {
    @Test("Finom = privacy zone, business bank: work, admin, no organization, no LLM")
    func finom() {
        let window = Fixture.window(Fixture.Bundle.finomWebApp, app: "Finom", title: "Finom – Transaktionen",
                                    url: "https://app.finom.co/transactions")
        let result = Fixture.classify(window).result
        let c = result.classification
        #expect(c.categoryID == "finance")
        #expect(c.scope == .work)
        #expect(c.organization == nil)
        #expect(c.projectName == nil)
        #expect(c.activityType == .admin)
        #expect(c.isPrivacyZone)
        #expect(c.source == .privacyZone)
        #expect(c.topic == nil)
        #expect(!c.needsReview)
        #expect(!result.shouldAskLLM)
        #expect(result.matchedRuleIDs.isEmpty)
    }

    @Test("Finom recognised by app name with another web-app bundle ID")
    func finomByName() {
        let window = Fixture.window("com.apple.Safari.WebApp.OTHER", app: "Finom", title: "Finom")
        let c = Fixture.classify(window).result.classification
        #expect(c.isPrivacyZone && c.scope == .work && c.categoryID == "finance")
    }

    @Test("Sparkasse URL in Safari = privacy zone, personal finance")
    func sparkasse() {
        let window = Fixture.safari("https://banking.sparkasse.de/konto?id=1", title: "Kontostand", profile: "Agency")
        let result = Fixture.classify(window).result
        #expect(result.classification.categoryID == "finance")
        #expect(result.classification.scope == .personal)
        #expect(result.classification.activityType == .admin)
        #expect(result.classification.isPrivacyZone)
        #expect(!result.shouldAskLLM)
    }

    @Test("Finanzfluss web app and password managers")
    func otherZones() {
        let finanzfluss = Fixture.window("com.apple.Safari.WebApp.00000000-0000-4000-8000-000000000002", app: "Finanzfluss Copilot")
        let c1 = Fixture.classify(finanzfluss).result.classification
        #expect(c1.isPrivacyZone && c1.categoryID == "finance" && c1.scope == .personal)

        let onePassword = Fixture.window("com.1password.1password", app: "1Password", title: "Vault")
        let c2 = Fixture.classify(onePassword).result.classification
        #expect(c2.isPrivacyZone && c2.categoryID == "system" && c2.scope == .unknown)

        let login = Fixture.chrome("https://accounts.google.com/signin", title: "Anmelden")
        let c3 = Fixture.classify(login).result.classification
        #expect(c3.isPrivacyZone && c3.categoryID == "system")
    }

    @Test("Privacy zone from features alone (window no longer available)")
    func featuresOnly() {
        let features = ContextFeatures(bundleID: Fixture.Bundle.safari, appName: "Safari", isBrowser: true,
                                       host: "sparkasse.de", domain: "sparkasse.de")
        let result = Fixture.engine().classify(features, window: nil, recent: Fixture.recent())
        #expect(result.classification.isPrivacyZone)
    }

    @Test("Privacy zones beat user rules")
    func beatsUserRules() {
        let rule = Fixture.rule(id: 5, .domain("sparkasse.de"), origin: .user, category: "coding", scope: .work)
        let result = Fixture.classify(Fixture.safari("https://sparkasse.de"), rules: [rule]).result
        #expect(result.classification.source == .privacyZone)
        #expect(result.matchedRuleIDs.isEmpty)
    }
}

@Suite("RuleEngine – the user's scenarios")
struct RuleEngineScenarioTests {
    @Test("YouTube in a work profile is a distraction", arguments: [
        "https://www.youtube.com/watch?v=abc", "https://youtu.be/abc", "https://music.youtube.com/watch?v=1", "https://m.youtube.com/",
    ])
    func youtube(url: String) {
        let result = Fixture.classify(Fixture.chrome(url, title: "Swift Tutorial - YouTube", profile: "Agency")).result
        let c = result.classification
        #expect(c.categoryID == "entertainment")
        #expect(c.productivity == .distracting)
        #expect(c.scope == .personal)
        #expect(c.projectName == nil)
        #expect(c.organization == nil)
        #expect(c.source == .builtInRule)
        #expect(c.activityType == .consumption)
        // "Ausgewogen": a built-in rule is only a hint, the local AI is asked once (docs/11).
        #expect(result.shouldAskLLM)
    }

    @Test("Spotify (app and web player) is a distraction")
    func spotify() {
        let app = Fixture.classify(Fixture.window("com.spotify.client", app: "Spotify", title: "Song")).result.classification
        #expect(app.categoryID == "entertainment" && app.scope == .personal && app.confidence == RuleEngine.appRuleConfidence)
        let web = Fixture.classify(Fixture.safari("https://open.spotify.com/playlist/1", profile: "Products")).result.classification
        #expect(web.categoryID == "entertainment" && web.scope == .personal)
    }

    @Test("Gmail in the private Chrome profile \"Alex\" = personal communication")
    func gmailPersonal() {
        let window = Fixture.chrome("https://mail.google.com/mail/u/0/#inbox",
                                    title: "Posteingang (3) - fixture.privat@gmail.com - Gmail", profile: "Alex")
        let result = Fixture.classify(window).result
        let c = result.classification
        #expect(c.categoryID == "communication")
        #expect(c.scope == .personal)
        #expect(c.activityType == .other)
        #expect(c.organization == nil)
        #expect(c.projectName == nil)
        #expect(c.source == .contextRule)
        #expect(!c.needsReview)
        // A browser profile is not a personal rule: the AI is asked once.
        #expect(result.shouldAskLLM)
    }

    @Test("Gmail with an @products.com account = work for Products, even in the private profile")
    func gmailProdukte() {
        let window = Fixture.chrome("https://mail.google.com/mail/u/1/#inbox",
                                    title: "Inbox (2) - fixture@products.com - Gmail", profile: "Alex")
        let result = Fixture.classify(window).result
        let c = result.classification
        #expect(c.categoryID == "communication")
        #expect(c.scope == .work)
        #expect(c.organization == "Products")
        #expect(c.projectName == "Products – General")
        #expect(c.activityType == .communication)
        #expect(c.source == .contextRule)
        #expect(result.shouldAskLLM)
    }

    @Test("Gmail in the Agency profile = work for Agency (collective project)")
    func gmailAgentur() {
        let window = Fixture.safari("https://mail.google.com/mail/u/0/", title: "Inbox - info@client.com - Gmail", profile: "Agency")
        let c = Fixture.classify(window).result.classification
        #expect(c.scope == .work && c.organization == "Agency" && c.projectName == "Agency – General")
    }

    @Test("Private profile + Keep / Docs = personal, keeps the service category")
    func privateServices() {
        let keep = Fixture.classify(Fixture.chrome("https://keep.google.com/u/0/", title: "Google Notizen", profile: "Alex")).result.classification
        #expect(keep.categoryID == "planning" && keep.scope == .personal && keep.activityType == .other)

        let docs = Fixture.classify(Fixture.safari("https://docs.google.com/document/d/x", title: "Proposal Müller Bau", profile: "Persönlich"))
            .result.classification
        #expect(docs.categoryID == "documents" && docs.scope == .personal && docs.projectName == nil)
    }

    @Test("localhost in the private profile with a VS Code project 10 min ago = work on that project")
    func localhostWithRecentProject() {
        let window = Fixture.chrome("http://localhost:3000/dashboard", title: "Dashboard", profile: "Alex")
        let result = Fixture.classify(window, recent: Fixture.recent(project: "agency-web", minutesAgo: 10)).result
        let c = result.classification
        #expect(c.categoryID == "coding")
        #expect(c.scope == .work)
        #expect(c.projectName == "agency-web")
        #expect(c.organization == "Agency")
        #expect(c.activityType == .implementation)
        #expect(c.confidence == 0.9)
        #expect(c.source == .contextRule)
        #expect(!result.shouldAskLLM)
    }

    @Test("localhost uses the known project's organization")
    func localhostKnownProject() {
        let c = Fixture.classify(Fixture.safari("http://127.0.0.1:8080"), recent: Fixture.recent(project: "acme-shop")).result.classification
        #expect(c.projectName == "Acme")
        #expect(c.organization == "Products")
    }

    @Test("localhost without a recent code project = work without project", arguments: [nil, 45.0])
    func localhostWithoutProject(minutesAgo: Double?) {
        let recent = minutesAgo.map { Fixture.recent(project: "agency-web", minutesAgo: $0) } ?? Fixture.recent()
        let result = Fixture.classify(Fixture.chrome("http://myapp.test/", profile: "Alex"), recent: recent).result
        let c = result.classification
        #expect(c.categoryID == "coding")
        #expect(c.scope == .work)
        #expect(c.projectName == nil)
        #expect(c.organization == "Agency")
        // Without a known project, localhost is not decided by a personal rule.
        #expect(result.shouldAskLLM)
    }

    @Test("Google search in the Agency profile = work / Agency / Other, review + LLM")
    func googleSearchAgentur() {
        let window = Fixture.chrome("https://www.google.com/search?q=solarspeicher+preise", title: "solarspeicher preise - Google Suche",
                                    profile: "Agency")
        let result = Fixture.classify(window).result
        let c = result.classification
        #expect(c.categoryID == "research")
        #expect(c.scope == .work)
        #expect(c.organization == "Agency")
        #expect(c.projectName == "Other")
        #expect(c.activityType == .research)
        #expect(c.needsReview)
        #expect(c.source == .fallback)
        #expect(c.confidence == RuleEngine.fallbackConfidence)
        #expect(result.shouldAskLLM)
    }

    @Test("Google search in the Products profile goes to Products's collective project")
    func googleSearchProdukte() {
        let c = Fixture.classify(Fixture.safari("https://www.google.de/search?q=steuer", profile: "Products")).result.classification
        #expect(c.scope == .work && c.organization == "Products" && c.projectName == "Products – General" && c.needsReview)
    }

    @Test("Google search in the private profile: personal, unless a code project is active")
    func googleSearchPrivate() {
        let window = Fixture.chrome("https://www.google.com/search?q=rezept", title: "rezept - Google Suche", profile: "Alex")
        let idle = Fixture.classify(window, recent: Fixture.recent()).result
        #expect(idle.classification.scope == .personal)
        #expect(idle.classification.categoryID == "research")
        #expect(idle.classification.projectName == nil)
        #expect(idle.classification.organization == nil)
        #expect(idle.classification.needsReview)
        #expect(idle.shouldAskLLM)

        let coding = Fixture.classify(window, recent: Fixture.recent(project: "acme-web", minutesAgo: 5)).result.classification
        #expect(coding.scope == .work)
        #expect(coding.organization == "Agency")
        #expect(coding.projectName == "Other")
    }

    @Test("Coding sites in the private profile count as work while a code project is active")
    func codingSitePrivateProfile() {
        let window = Fixture.chrome("https://github.com/apple/swift/issues", title: "Issues", profile: "Alex")
        #expect(Fixture.classify(window, recent: Fixture.recent(project: "acme-web")).result.classification.scope == .work)
        #expect(Fixture.classify(window, recent: Fixture.recent()).result.classification.scope == .personal)
    }

    @Test("Unknown app → fallback and LLM")
    func unknownApp() {
        let result = Fixture.classify(Fixture.window("com.example.Mystery", app: "Mystery", title: "Start")).result
        let c = result.classification
        #expect(result.shouldAskLLM)
        #expect(c.source == .fallback)
        #expect(c.categoryID == "research")
        #expect(c.scope == .work && c.organization == "Agency" && c.projectName == "Other")
        #expect(c.needsReview)
    }

    @Test("Unknown domain without profile → fallback and LLM")
    func unknownDomain() {
        let result = Fixture.classify(Fixture.safari("https://some-blog.example/post", title: "Post")).result
        #expect(result.shouldAskLLM)
        #expect(result.classification.source == .fallback)
    }

    @Test("LLM disabled: never ask")
    func llmDisabled() {
        var settings = Fixture.settings
        settings.llmEnabled = false
        let result = Fixture.classify(Fixture.window("com.example.Mystery", app: "Mystery"), settings: settings).result
        #expect(!result.shouldAskLLM)
        #expect(result.classification.needsReview)
    }
}

@Suite("RuleEngine – apps and projects")
struct RuleEngineAppTests {
    @Test("VS Code with a workspace = coding on that project")
    func vsCode() {
        let result = Fixture.classify(Fixture.window(Fixture.Bundle.vsCode, app: "Code", title: "main.swift — agency-web")).result
        let c = result.classification
        #expect(c.categoryID == "coding")
        #expect(c.scope == .work)
        #expect(c.projectName == "agency-web")
        #expect(c.organization == "Agency")
        #expect(c.activityType == .implementation)
        #expect(c.source == .projectRule)
        #expect(c.confidence == 0.9)
        #expect(!result.shouldAskLLM)
    }

    @Test("Folder hints map to known projects by keyword, with the project's organization")
    func knownProjectKeyword() {
        let c = Fixture.classify(Fixture.window(Fixture.Bundle.cursor, app: "Cursor", title: "index.ts — acme-shop"),
                                 recent: Fixture.recent(), rules: []).result.classification
        #expect(c.projectName == "Acme")
        #expect(c.organization == "Products")
    }

    @Test("Known project organization beats the work profile")
    func projectOrganizationBeatsProfile() {
        let window = Fixture.safari("https://www.figma.com/file/x", title: "Acme Redesign – Figma", profile: "Agency")
        let c = Fixture.classify(window).result.classification
        #expect(c.categoryID == "design")
        #expect(c.projectName == "Acme")
        #expect(c.organization == "Products")
        #expect(c.source == .projectRule)
    }

    @Test("Word document below a project root = documents, implementation")
    func wordWithProject() {
        let window = Fixture.window(Fixture.Bundle.word, app: "Microsoft Word", title: "Proposal.docx",
                                    path: "/Users/test/Documents/Agency/Client Müller/Proposal.docx")
        let c = Fixture.classify(window).result.classification
        #expect(c.categoryID == "documents" && c.projectName == "Client Müller" && c.activityType == .implementation)
        #expect(c.confidence == 0.9 && c.source == .projectRule)
    }

    @Test("Word without project = documents, work, other")
    func wordWithoutProject() {
        let result = Fixture.classify(Fixture.window(Fixture.Bundle.word, app: "Microsoft Word", title: "Dokument1")).result
        let c = result.classification
        #expect(c.categoryID == "documents" && c.scope == .work && c.activityType == .other && c.projectName == nil)
        #expect(c.source == .builtInRule && c.confidence == RuleEngine.appRuleConfidence)
        #expect(result.shouldAskLLM)
    }

    @Test("App defaults: activity types and scopes")
    func appDefaults() {
        let zoom = Fixture.classify(Fixture.window("us.zoom.xos", app: "zoom.us", title: "Zoom Meeting")).result.classification
        #expect(zoom.categoryID == "meetings" && zoom.activityType == .meeting && zoom.scope == .work)

        let claude = Fixture.classify(Fixture.window("com.anthropic.claudefordesktop", app: "Claude", title: "Claude")).result.classification
        #expect(claude.categoryID == "ai" && claude.activityType == .research)

        let whatsapp = Fixture.classify(Fixture.window("net.whatsapp.WhatsApp", app: "WhatsApp", title: "WhatsApp")).result.classification
        #expect(whatsapp.categoryID == "personal" && whatsapp.scope == .personal)

        let slack = Fixture.classify(Fixture.window("com.tinyspeck.slackmacgap", app: "Slack", title: "general")).result.classification
        #expect(slack.categoryID == "communication" && slack.scope == .work && slack.activityType == .communication)

        let mail = Fixture.classify(Fixture.window("com.apple.mail", app: "Mail", title: "Eingang")).result.classification
        #expect(mail.categoryID == "communication" && mail.scope == .unknown && mail.organization == nil)

        let meet = Fixture.classify(Fixture.chrome("https://meet.google.com/abc-defg-hij", profile: "Agency")).result.classification
        #expect(meet.categoryID == "meetings" && meet.activityType == .meeting && meet.organization == "Agency")
    }

    @Test("Finder in a project folder = system, project, admin")
    func finder() {
        let window = Fixture.window(Fixture.Bundle.finder, app: "Finder", title: "Client Müller",
                                    path: "/Users/test/Documents/Agency/Client Müller")
        let c = Fixture.classify(window).result.classification
        #expect(c.categoryID == "system" && c.projectName == "Client Müller" && c.activityType == .admin && c.scope == .work)
    }

    @Test("Known project in the title of an unknown site: the project decides, no LLM")
    func projectWithoutCategory() {
        let result = Fixture.classify(Fixture.safari("https://portal.example.net/tickets", title: "Müller Bau Tickets")).result
        let c = result.classification
        #expect(c.projectName == "Müller Bau")
        #expect(c.organization == "Agency")
        #expect(c.categoryID == "research")
        #expect(c.source == .projectRule)
        #expect(!c.needsReview)
        #expect(!result.shouldAskLLM)
    }
}

@Suite("RuleEngine – user and learned rules")
struct RuleEngineRuleTests {
    @Test("User rule beats built-in rule")
    func userRuleBeatsBuiltIn() {
        let rule = Fixture.rule(id: 7, .domain("youtube.com"), origin: .user, category: "research", scope: .work)
        let result = Fixture.classify(Fixture.chrome("https://www.youtube.com/watch?v=wwdc", profile: "Agency"), rules: [rule]).result
        let c = result.classification
        #expect(c.categoryID == "research")
        #expect(c.scope == .work)
        #expect(c.organization == "Agency")
        #expect(c.source == .userRule)
        #expect(c.confidence == RuleEngine.ruleConfidence)
        #expect(result.matchedRuleIDs == [7])
        #expect(!result.shouldAskLLM)
    }

    @Test("User rules beat learned rules; all matched IDs are returned")
    func userBeatsLearned() {
        let learned = Fixture.rule(id: 2, .domain("example.org"), origin: .learned, category: "research", scope: .personal, priority: 50)
        let user = Fixture.rule(id: 1, .domain("example.org"), origin: .user, category: "design")
        let result = Fixture.classify(Fixture.safari("https://app.example.org/x"), rules: [learned, user]).result
        #expect(result.classification.categoryID == "design")
        #expect(result.classification.scope == .personal) // filled by the learned rule
        #expect(result.classification.source == .userRule)
        #expect(result.matchedRuleIDs == [1, 2])
    }

    @Test("Learned rules: matched IDs returned, profile-specific rule first")
    func learnedRules() {
        let plain = Fixture.rule(id: 11, .domain("client-shop.de"), origin: .learned, category: "research", scope: .personal)
        let profiled = Fixture.rule(id: 12, .domain("client-shop.de"), and: .browserProfile("Agency"), origin: .learned,
                                    category: "research", scope: .work, project: "Client Shop", priority: RuleLearner.profileSpecificPriority)
        let rules = [plain, profiled]

        let inAgentur = Fixture.classify(Fixture.chrome("https://www.client-shop.de/admin", profile: "Agency"), rules: rules).result
        #expect(inAgentur.matchedRuleIDs == [12, 11])
        #expect(inAgentur.classification.scope == .work)
        #expect(inAgentur.classification.projectName == "Client Shop")
        #expect(inAgentur.classification.organization == "Agency")
        #expect(inAgentur.classification.source == .learnedRule)

        let elsewhere = Fixture.classify(Fixture.chrome("https://client-shop.de/", profile: "Alex"), rules: rules).result
        #expect(elsewhere.matchedRuleIDs == [11])
        #expect(elsewhere.classification.scope == .personal)
        #expect(elsewhere.classification.projectName == nil)
    }

    @Test("Project-hint rule maps a folder to another project; personal hint rule removes the project")
    func projectHintRules() {
        let mapping = Fixture.rule(id: 21, .projectHint("agency-web"), origin: .learned, scope: .work, project: "Agency Website", organization: "Agency")
        let window = Fixture.window(Fixture.Bundle.vsCode, app: "Code", title: "a.ts — agency-web")
        let mapped = Fixture.classify(window, rules: [mapping]).result
        #expect(mapped.classification.projectName == "Agency Website")
        #expect(mapped.classification.categoryID == "coding")
        #expect(mapped.matchedRuleIDs == [21])

        let personal = Fixture.rule(id: 22, .projectHint("dotfiles-tool"), origin: .learned, scope: .personal)
        let hobby = Fixture.classify(Fixture.window(Fixture.Bundle.vsCode, app: "Code", title: "zshrc — dotfiles-tool"), rules: [personal])
            .result.classification
        #expect(hobby.scope == .personal)
        #expect(hobby.projectName == nil)
        #expect(hobby.organization == nil)
    }

    @Test("Rule review flag is passed through")
    func needsReview() {
        let rule = Fixture.rule(id: 3, .bundleID("com.example.Mystery"), origin: .user, category: "design", needsReview: true)
        let c = Fixture.classify(Fixture.window("com.example.Mystery", app: "Mystery"), rules: [rule]).result.classification
        #expect(c.needsReview && c.categoryID == "design" && c.activityType == .implementation)
    }

    @Test("Built-in rules from the database replace the defaults")
    func storedBuiltIns() {
        let stored = Fixture.rule(id: 100, .appName("Mystery"), origin: .builtIn, category: "design")
        let result = Fixture.classify(Fixture.window("com.example.Mystery", app: "Mystery"), rules: [stored]).result
        #expect(result.classification.categoryID == "design")
        #expect(result.classification.source == .builtInRule)
        #expect(result.matchedRuleIDs.isEmpty)
    }

    @Test("Suggested review topic is the search query or the title")
    func topic() {
        let search = ContextFeatures(bundleID: "b", appName: "a", searchQuery: "solarspeicher", normalizedTitle: "x")
        #expect(RuleEngine.suggestedTopic(for: search) == "Search: solarspeicher")
        #expect(RuleEngine.suggestedTopic(for: ContextFeatures(bundleID: "b", appName: "a", normalizedTitle: "Titel")) == "Titel")
        #expect(RuleEngine.suggestedTopic(for: ContextFeatures(bundleID: "b", appName: "a")) == nil)
    }
}
