import Foundation
import Testing
import TrackerCore
@testable import TrackerClassification

@Suite("LLM answer merged with a folder project")
struct LLMMergeTests {
    /// An editor without a built-in rule, document below a project root: project from the folder, category open.
    static let window = Fixture.window(
        "com.example.TextEditor", app: "TextEditor", title: "notes.txt",
        path: "/Users/test/Documents/Agency/client-x/src/notes.txt"
    )

    static func rules() -> (features: ContextFeatures, rules: Classification, engine: RuleEngine) {
        let (features, result) = Fixture.classify(window, projects: [])
        return (features, result.classification, Fixture.engine(projects: []))
    }

    @Test("The rules give the folder project and ask the LLM for the category")
    func precondition() {
        let (features, rules, _) = Self.rules()
        #expect(features.projectHint == "client-x")
        #expect(rules.projectName == "client-x" && rules.source == .projectRule && rules.scope == .work)
    }

    @Test("An answer without project keeps the folder project, takes the category")
    func keepsFolderProject() {
        let (features, rules, engine) = Self.rules()
        let answer = Classification(categoryID: "documents", scope: .work, projectName: nil, organization: "Agency",
                                    activityType: .implementation, confidence: 0.8, source: .llm, needsReview: true)
        let merged = engine.merging(llmAnswer: answer, into: rules, features: features)
        #expect(merged.projectName == "client-x")
        #expect(merged.scope == .work)
        #expect(merged.categoryID == "documents")
        #expect(merged.activityType == .implementation)
        #expect(merged.source == .llm)
        #expect(merged.confidence == 0.8)
        #expect(!merged.needsReview)
    }

    @Test("The catch-all project of the LLM does not replace the folder project")
    func catchAllDoesNotWin() {
        let (features, rules, engine) = Self.rules()
        let answer = Classification(categoryID: "research", scope: .work, projectName: "Other", organization: "Agency",
                                    activityType: .research, confidence: 0.5, source: .llm, needsReview: true)
        #expect(engine.merging(llmAnswer: answer, into: rules, features: features).projectName == "client-x")
    }

    @Test("A contradicting answer (distraction) keeps the rule category and is flagged")
    func contradiction() {
        let (features, rules, engine) = Self.rules()
        let answer = Classification(categoryID: "entertainment", scope: .personal, confidence: 0.7, source: .llm)
        let merged = engine.merging(llmAnswer: answer, into: rules, features: features)
        #expect(merged.categoryID == rules.categoryID)
        #expect(merged.projectName == "client-x" && merged.scope == .work)
        #expect(merged.needsReview)
    }

    @Test("Without a folder project the answer is used as it is")
    func noFolderProject() {
        let (features, result) = Fixture.classify(Fixture.safari("https://unknown-site.example/x", title: "Something"))
        let answer = Classification(categoryID: "research", scope: .work, projectName: "Other", organization: "Agency",
                                    confidence: 0.5, source: .llm, needsReview: true)
        #expect(Fixture.engine().merging(llmAnswer: answer, into: result.classification, features: features) == answer)
    }
}

@Suite("Recent code project")
struct RecentCodeProjectTests {
    static let coding = Classification(categoryID: "coding", scope: .work, projectName: "acme", organization: "Agency",
                                       confidence: 0.9, source: .projectRule)
    static let editor = ContextFeatures(bundleID: Fixture.Bundle.vsCode, appName: "Code", projectHint: "acme")

    @Test("Noting the open context on every sample keeps the project current (not the segment start)")
    func refreshedPerSample() {
        var recent = RecentContext(now: Fixture.now)
        // One long VS Code segment from 0 to 31 min, noted on every sample.
        for minute in stride(from: 0, through: 31, by: 1) {
            recent.note(features: Self.editor, classification: Self.coding, at: Fixture.now.addingTimeInterval(Double(minute) * 60))
        }
        recent.now = Fixture.now.addingTimeInterval(31 * 60 + 5)
        #expect(recent.codeProject(within: 30 * 60)?.name == "acme")
    }

    @Test("The editor in front wins over a background agent; the agent is only a fallback")
    func foregroundBeatsBackground() {
        var recent = RecentContext(now: Fixture.now)
        recent.note(features: Self.editor, classification: Self.coding, at: Fixture.now)
        recent.noteBackgroundCodeProject("other-project", at: Fixture.now.addingTimeInterval(60))
        recent.now = Fixture.now.addingTimeInterval(120)
        #expect(recent.codeProject(within: 30 * 60)?.name == "acme")

        // No editor within the window: the background agent's project is used.
        recent.now = Fixture.now.addingTimeInterval(31 * 60)
        recent.noteBackgroundCodeProject("other-project", at: recent.now)
        #expect(recent.codeProject(within: 30 * 60)?.name == "other-project")
    }

    @Test("Localhost goes to the foreground code project while Claude Code works on another one")
    func localhostAttribution() {
        var recent = RecentContext(now: Fixture.now)
        recent.note(features: Self.editor, classification: Self.coding, at: Fixture.now)
        recent.noteBackgroundCodeProject("Müller Bau", at: Fixture.now.addingTimeInterval(10))
        recent.now = Fixture.now.addingTimeInterval(20)
        let localhost = Fixture.chrome("http://localhost:3000/", profile: "Agency")
        let c = Fixture.classify(localhost, recent: recent, projects: []).result.classification
        #expect(c.projectName == "acme")
    }
}

@Suite("Privacy and file system safety of feature extraction")
struct FeatureSafetyTests {
    @Test("Withheld browser content gives app, host and profile only")
    func withheld() {
        var window = Fixture.chrome("https://example.com", title: "My account – alice@example.com", profile: "Agency")
        window.contentWithheld = true
        let features = Fixture.extractor().features(for: window)
        #expect(features.host == "example.com")
        #expect(features.browserProfile == "Agency")
        #expect(features.normalizedTitle == nil)
        #expect(features.accountEmail == nil)
        #expect(features.projectHint == nil)
    }

    /// Records the paths the extractor checks.
    final class CheckedPaths: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        func add(_ path: String) { lock.withLock { paths.append(path) } }
        var all: [String] { lock.withLock { paths } }
    }

    @Test("Automounter folders are never walked")
    func noWalkOnAutomounts() {
        let checked = CheckedPaths()
        let extractor = FeatureExtractor(settings: TrackerSettings(), projects: [], fileExists: { path in
            checked.add(path)
            return false
        }, homeDirectory: Fixture.home)
        for path in ["/net/nas/projekte/client/a.docx", "/Network/Servers/nas/client/a.docx"] {
            let window = Fixture.window(Fixture.Bundle.word, app: "Microsoft Word", title: "a", path: path)
            #expect(extractor.features(for: window).projectHint == nil)
        }
        #expect(checked.all.isEmpty)
    }

    @Test("Paths below a network mount are recognised by string comparison only")
    func mountPrefix() {
        let mounts = ["/Volumes/NAS", "/Volumes/Team Share"]
        #expect(MountTable.isBelow("/Volumes/NAS", anyOf: mounts))
        #expect(MountTable.isBelow("/Volumes/NAS/a/b/.git", anyOf: mounts))
        #expect(MountTable.isBelow("/Volumes/Team Share/x", anyOf: mounts))
        #expect(!MountTable.isBelow("/Volumes/NAS2/a", anyOf: mounts))
        #expect(!MountTable.isBelow("/Users/test/code", anyOf: mounts))
    }

    @Test("Reading the mount table works and never lists the root volume")
    func mountTable() {
        let mounts = MountTable.nonLocalMountPoints()
        #expect(!mounts.contains("/"))
        // The local system volume is not a network share.
        #expect(!MountTable.isOnNonLocalVolume("/Users"))
        #expect(FeatureExtractor.defaultFileExists("/"))
    }
}
