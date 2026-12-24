import Foundation
import TrackerCore
@testable import TrackerClassification

/// Shared fixtures. All paths live under a fake home folder; the file system is never touched.
enum Fixture {
    static let home = "/Users/test"
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    enum Bundle {
        static let safari = "com.apple.Safari"
        static let chrome = "com.google.Chrome"
        static let orbit = "com.dearnode.orbit"
        static let vsCode = "com.microsoft.VSCode"
        static let cursor = "com.todesktop.230313mzl4w4u92"
        static let zed = "dev.zed.Zed"
        static let vsCodium = "com.vscodium"
        static let terminal = "com.apple.Terminal"
        static let iTerm = "com.googlecode.iterm2"
        static let ghostty = "com.mitchellh.ghostty"
        static let warp = "dev.warp.Warp-Stable"
        static let word = "com.microsoft.Word"
        static let excel = "com.microsoft.Excel"
        static let finder = "com.apple.finder"
        static let preview = "com.apple.Preview"
        static let finomWebApp = "com.apple.Safari.WebApp.00000000-0000-4000-8000-000000000001"
    }

    /// Settings with a project root below the fake home, a private browser profile and a work account.
    static var settings: TrackerSettings {
        var settings = TrackerSettings()
        settings.browserProfiles.append(BrowserProfileRule(profileName: "Alex", scope: .personal))
        settings.accountRules = [AccountRule(emailPattern: "@products.com", scope: .work, organization: "Products")]
        settings.projectRoots = ["~/Documents/Agency"]
        return settings
    }

    static let projects: [Project] = [
        Project(id: 1, name: "Müller Bau", organization: "Agency", keywords: ["mbau", "ab"], createdAt: now),
        Project(id: 2, name: "Acme", organization: "Products", keywords: ["acme-shop"], createdAt: now),
        Project(id: 3, name: "Altkunde", organization: "Agency", isArchived: true, createdAt: now),
    ]

    static func extractor(
        settings: TrackerSettings = Fixture.settings,
        projects: [Project] = Fixture.projects,
        gitRepositories: Set<String> = []
    ) -> FeatureExtractor {
        let gitFolders = Set(gitRepositories.map { $0 + "/.git" })
        return FeatureExtractor(settings: settings, projects: projects, fileExists: { gitFolders.contains($0) }, homeDirectory: home)
    }

    static func window(
        _ bundleID: String,
        app: String,
        title: String? = nil,
        url: String? = nil,
        path: String? = nil,
        tab: String? = nil,
        profile: String? = nil,
        isPrivate: Bool = false
    ) -> WindowSnapshot {
        WindowSnapshot(
            bundleID: bundleID,
            appName: app,
            pid: 42,
            windowTitle: title,
            documentPath: path,
            url: url,
            tabTitle: tab,
            browserProfile: profile,
            isPrivateWindow: isPrivate
        )
    }

    static func chrome(_ url: String?, title: String? = nil, profile: String? = nil) -> WindowSnapshot {
        window(Bundle.chrome, app: "Google Chrome", title: title, url: url, profile: profile)
    }

    static func safari(_ url: String?, title: String? = nil, profile: String? = nil) -> WindowSnapshot {
        window(Bundle.safari, app: "Safari", title: title, url: url, profile: profile)
    }

    static func recent(project: String? = nil, minutesAgo: Double = 10) -> RecentContext {
        RecentContext(
            lastCodeProject: project.map { RecentContext.CodeProject(name: $0, at: now.addingTimeInterval(-minutesAgo * 60)) },
            now: now
        )
    }

    static func engine(
        settings: TrackerSettings = Fixture.settings,
        rules: [ClassificationRule] = [],
        projects: [Project] = Fixture.projects
    ) -> RuleEngine {
        RuleEngine(settings: settings, rules: rules, projects: projects, now: now)
    }

    /// Extracts features and classifies in one go.
    static func classify(
        _ window: WindowSnapshot,
        recent: RecentContext = Fixture.recent(),
        settings: TrackerSettings = Fixture.settings,
        rules: [ClassificationRule] = [],
        projects: [Project] = Fixture.projects,
        gitRepositories: Set<String> = []
    ) -> (features: ContextFeatures, result: RuleResult) {
        let features = extractor(settings: settings, projects: projects, gitRepositories: gitRepositories).features(for: window)
        let result = engine(settings: settings, rules: rules, projects: projects).classify(features, window: window, recent: recent)
        return (features, result)
    }

    static func rule(
        id: Int64,
        _ matcher: RuleMatcher,
        and andMatcher: RuleMatcher? = nil,
        origin: RuleOrigin,
        category: String? = nil,
        scope: Scope? = nil,
        project: String? = nil,
        organization: String? = nil,
        needsReview: Bool? = nil,
        priority: Int = 0
    ) -> ClassificationRule {
        ClassificationRule(
            id: id,
            matcher: matcher,
            andMatcher: andMatcher,
            categoryID: category,
            scope: scope,
            projectName: project,
            organization: organization,
            needsReview: needsReview,
            priority: priority,
            origin: origin,
            createdAt: now
        )
    }
}

/// A named table row for parameterized tests.
struct Case<Input: Sendable, Expected: Sendable>: Sendable, CustomStringConvertible {
    let input: Input
    let expected: Expected
    let label: String

    init(_ input: Input, _ expected: Expected, _ label: String = "") {
        self.input = input
        self.expected = expected
        self.label = label
    }

    var description: String { label.isEmpty ? "\(input)" : label }
}
