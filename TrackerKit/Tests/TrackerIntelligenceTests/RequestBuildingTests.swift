import Foundation
import Testing
import TrackerCore
@testable import TrackerIntelligence

@Suite("LLMClassificationRequest.make")
struct RequestBuildingTests {
    private func make(
        _ window: WindowSnapshot,
        features: ContextFeatures? = nil,
        ocr: String? = nil,
        recent: [String] = [],
        projects: [Project] = [],
        areas: [Area] = [],
        hints: [String] = [],
        settings: TrackerSettings = TrackerSettings()
    ) -> LLMClassificationRequest? {
        LLMClassificationRequest.make(
            window: window,
            features: features ?? Fixtures.features(for: window),
            ocrText: ocr,
            recent: recent,
            projects: projects,
            areas: areas,
            learnedHints: hints,
            settings: settings
        )
    }

    // MARK: Privacy gate

    @Test func privacyZoneAppGivesNil() {
        let finom = Fixtures.window(bundleID: "com.apple.Safari.WebApp.00000000-0000-4000-8000-000000000001", appName: "Finom")
        #expect(make(finom) == nil)
        #expect(make(Fixtures.window(bundleID: "com.1password.1password", appName: "1Password")) == nil)
    }

    @Test func privacyZoneDomainGivesNil() {
        let bank = Fixtures.window(title: "Online-Banking", url: "https://banking.sparkasse.de/konto?id=1")
        #expect(make(bank) == nil)
    }

    @Test func privacyZoneHostFromFeaturesGivesNil() {
        // URL missing in the snapshot, but the feature extractor saw the host.
        let window = Fixtures.window(title: "Konto")
        var features = Fixtures.features(for: window)
        features.host = "app.finom.co"
        #expect(make(window, features: features) == nil)
    }

    @Test func privateWindowGivesNil() {
        #expect(make(Fixtures.window(url: "https://example.com/a", isPrivate: true)) == nil)
    }

    @Test("Withheld or pending browser content and browsers without a host give nil (fail closed)")
    func withheldBrowserContentGivesNil() {
        var withheld = Fixtures.window(bundleID: "com.google.Chrome", appName: "Google Chrome", title: nil)
        withheld.contentWithheld = true
        #expect(make(withheld) == nil)

        var pending = Fixtures.window()
        pending.contentPending = true
        #expect(make(pending) == nil)

        // A browser window without a known host, even when nothing marked it (e.g. Chrome without Automation).
        let chrome = Fixtures.window(bundleID: "com.google.Chrome", appName: "Google Chrome", title: "Mein Banking | DKB")
        var features = Fixtures.features(for: chrome)
        features.isBrowser = true
        #expect(make(chrome, features: features) == nil)
    }

    @Test func disabledLLMGivesNil() {
        var settings = TrackerSettings()
        settings.llmEnabled = false
        #expect(make(Fixtures.window(), settings: settings) == nil)
    }

    // MARK: Fields

    @Test func urlQueryAndFragmentAreRemoved() throws {
        let window = Fixtures.window(
            title: "solarspeicher - Google Suche",
            url: "https://www.google.com/search?q=solarspeicher+preise&hl=de#frag"
        )
        let request = try #require(make(window))
        #expect(request.urlPath == "/search")
        #expect(request.domain == "google.com")
        let prompt = PromptComposer.prompt(for: request)
        #expect(!prompt.contains("q="))
        #expect(!prompt.contains("hl=de"))
        #expect(!prompt.contains("frag"))
    }

    @Test func rootPathIsOmitted() throws {
        let request = try #require(make(Fixtures.window(url: "https://example.com/?a=1")))
        #expect(request.urlPath == nil)
    }

    @Test func documentNameIsOnlyTheFileName() throws {
        let window = Fixtures.window(
            bundleID: "com.microsoft.Word",
            appName: "Microsoft Word",
            title: "Proposal 2026",
            documentPath: "/Users/alex/Documents/Agency/Client X/Proposal 2026.docx"
        )
        let request = try #require(make(window))
        #expect(request.documentName == "Proposal 2026.docx")
        #expect(!PromptComposer.prompt(for: request).contains("/Users/"))

        let fileURL = Fixtures.window(documentPath: "file:///Users/alex/Desktop/Plan%20Q4.pdf")
        #expect(make(fileURL)?.documentName == "Plan Q4.pdf")
    }

    @Test func fieldsAreTruncated() throws {
        let longTitle = String(repeating: "Titel ", count: 100)
        let window = Fixtures.window(title: longTitle, url: "https://example.com/" + String(repeating: "p", count: 400))
        let request = try #require(make(
            window,
            features: Fixtures.features(for: window, searchQuery: String(repeating: "q", count: 300)),
            ocr: String(repeating: "Text ", count: 2000),
            recent: (1...10).map { "VS Code · Project \($0) · " + String(repeating: "x", count: 200) },
            projects: (1...40).map { Fixtures.project("Project \($0)") } + [Fixtures.project(String(repeating: "N", count: 200))],
            hints: (1...20).map { "Domain d\($0).de → Distraction " + String(repeating: "h", count: 200) }
        ))
        #expect(try #require(request.windowTitle).count <= LLMClassificationRequest.Limits.title)
        #expect(try #require(request.urlPath).count <= LLMClassificationRequest.Limits.urlPath)
        #expect(try #require(request.searchQuery).count <= LLMClassificationRequest.Limits.searchQuery)
        #expect(try #require(request.ocrExcerpt).count == 1500)
        #expect(request.recentContext.count == LLMClassificationRequest.Limits.recentCount)
        #expect(request.recentContext.allSatisfy { $0.count <= LLMClassificationRequest.Limits.recentLine })
        #expect(request.knownProjects.count == LLMClassificationRequest.Limits.projectCount)
        #expect(request.learnedHints.count == LLMClassificationRequest.Limits.hintCount)
        #expect(request.learnedHints.allSatisfy { $0.count <= LLMClassificationRequest.Limits.hint })
    }

    @Test func archivedAndDuplicateProjectsAreSkipped() throws {
        let request = try #require(make(
            Fixtures.window(),
            projects: [Fixtures.project("client-x"), Fixtures.project("Alt", archived: true), Fixtures.project("Client-X")]
        ))
        #expect(request.knownProjects == [KnownProject(name: "client-x", organization: "Agency")])
    }

    @Test func emptyStringsBecomeNil() throws {
        let request = try #require(make(Fixtures.window(title: "   "), ocr: " \n "))
        #expect(request.windowTitle == nil)
        #expect(request.ocrExcerpt == nil)
    }

    // MARK: Profile / account

    @Test func workProfileGivesScopeAndOrganization() throws {
        let request = try #require(make(Fixtures.window(profile: "Agency")))
        #expect(request.profileScope == .work)
        #expect(request.profileOrganization == "Agency")
    }

    @Test func privateProfileGivesPersonalScope() throws {
        let request = try #require(make(Fixtures.window(profile: "Persönlich")))
        #expect(request.profileScope == .personal)
        #expect(request.profileOrganization == nil)
    }

    @Test func accountRuleIsUsedButAddressIsNotPassedOn() throws {
        let window = Fixtures.window(title: "Posteingang", url: "https://mail.google.com/mail/u/1/#inbox")
        var settings = TrackerSettings()
        settings.accountRules = [AccountRule(emailPattern: "@products.com", scope: .work, organization: "Products")]
        let request = try #require(make(
            window, features: Fixtures.features(for: window, accountEmail: "Fixture@Products.com"), settings: settings
        ))
        #expect(request.profileScope == .work)
        #expect(request.profileOrganization == "Products")
        #expect(!PromptComposer.prompt(for: request).localizedCaseInsensitiveContains("fixture@"))
    }

    @Test func settingsFallbacksAreCarried() throws {
        var settings = TrackerSettings()
        settings.fallbackProjectName = "General"
        settings.defaultWorkOrganization = "Products"
        let request = try #require(make(Fixtures.window(), settings: settings))
        #expect(request.fallbackProjectName == "General")
        #expect(request.defaultWorkOrganization == "Products")
    }

    // MARK: Prompt

    @Test func promptContainsContextAndOCROnlyWhenPresent() throws {
        let request = try #require(make(
            Fixtures.window(),
            ocr: "Storage capacity 10 kWh",
            recent: ["VS Code · project client-x · 4 min ago"],
            projects: [Fixtures.project("client-x")],
            hints: ["Domain heise.de → Distraction"]
        ))
        let prompt = PromptComposer.prompt(for: request)
        #expect(prompt.contains("solar storage Vergleich"))
        #expect(prompt.contains("Storage capacity 10 kWh"))
        #expect(prompt.contains("- client-x (Agency)"))
        #expect(prompt.contains("4 min ago"))
        #expect(prompt.contains("heise.de → Distraction"))
        #expect(prompt.contains("Other"))

        let compact = request.compacted()
        #expect(compact.ocrExcerpt == nil)
        #expect(!PromptComposer.prompt(for: compact).contains("Storage capacity"))
    }

    @Test func instructionsListEveryCategoryAndTheUserRules() {
        let instructions = PromptComposer.instructions
        for category in BuiltInCategory.all {
            #expect(instructions.contains("- \(category.id): \(category.name)"))
        }
        for keyword in ["YouTube", "Spotify", "localhost", "work profile", "software development", "catch-all project"] {
            #expect(instructions.contains(keyword))
        }
    }

    // MARK: Areas and project details (docs/11)

    @Test func areasAndProjectDetailsReachThePrompt() throws {
        var areas = Area.defaults(createdAt: Fixtures.date).enumerated().map { index, area in
            var copy = area
            copy.id = Int64(index + 1)
            return copy
        }
        areas.append(Area(id: 9, name: "Archiv", colorHex: "#000000", symbol: "archivebox", kind: .work,
                          productivity: .productive, isArchived: true, createdAt: Fixtures.date))
        let longNotes = String(repeating: "Website relaunch ", count: 10)
        let projects = [
            Project(name: "Relaunch", organization: "Agency", areaID: 1, keywords: ["cms", "shop", "seo", "extra"],
                    notes: longNotes, createdAt: Fixtures.date),
            Project(name: "Alt-Area", areaID: 9, createdAt: Fixtures.date),
        ]
        let request = try #require(make(Fixtures.window(), projects: projects, areas: areas))
        #expect(request.knownAreas.map(\.name) == ["Agency", "Products", "Personal Hobbies", "Personal Media"])
        #expect(request.knownAreas[3].kind == .personal && request.knownAreas[3].productivity == .distracting)
        let relaunch = try #require(request.knownProjects.first)
        #expect(relaunch.areaID == 1 && relaunch.areaName == "Agency")
        #expect(relaunch.keywords == ["cms", "shop", "seo"])
        #expect((relaunch.notes?.count ?? 0) <= LLMClassificationRequest.Limits.projectNotes)
        #expect(request.knownProjects[1].areaID == nil) // archived area is not offered

        let prompt = PromptComposer.prompt(for: request)
        #expect(prompt.contains("Areas:"))
        #expect(prompt.contains("- Personal Media (personal, distracting)"))
        #expect(prompt.contains("- Agency (work, productive)"))
        #expect(!prompt.contains("Archiv ("))
        #expect(prompt.contains("- Relaunch (area Agency) – Website relaunch"))
        #expect(prompt.contains("keywords: cms, shop, seo"))

        let compact = request.compacted()
        #expect(compact.knownProjects.allSatisfy { $0.notes == nil && $0.keywords.isEmpty })
        #expect(compact.knownAreas == request.knownAreas)
    }

    @Test func instructionsAskForFiveWordTopicsAndAnArea() {
        let instructions = PromptComposer.instructions
        #expect(instructions.contains("at most 5 words"))
        #expect(!instructions.contains("6 words"))
        #expect(instructions.contains("areaName"))
        #expect(instructions.contains("No personal names, email addresses, numbers or URLs"))
    }
}
