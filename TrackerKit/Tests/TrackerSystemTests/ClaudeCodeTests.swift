import Foundation
import Testing
import TrackerCore
@testable import TrackerSystem

@Suite("Claude Code project matching")
struct ClaudeCodeProjectTests {
    let home = "/Users/alex"

    @Test("Directory naming matches Claude Code")
    func sanitize() {
        #expect(ClaudeCodeProjects.sanitize("/Users/alex/privacy_time_tracker") == "-Users-alex-privacy-time-tracker")
        #expect(ClaudeCodeProjects.sanitize("/Users/m/Ausführung 2.0") == "-Users-m-Ausf-hrung-2-0")
        #expect(ClaudeCodeProjects.matchKey("Dr. Erika Muster") == "dr-erika-muster")
    }

    @Test("Known project wins by case-insensitive suffix match")
    func knownProjectSuffix() {
        let hint = ClaudeCodeProjects.projectHint(
            forDirectoryName: "-Users-alex-privacy-time-tracker",
            knownProjects: ["Agency – General", "Privacy_Time_Tracker", "tracker"],
            homeDirectory: home
        )
        #expect(hint == "Privacy_Time_Tracker")
    }

    @Test("Suffix match needs a path boundary")
    func boundary() {
        let hint = ClaudeCodeProjects.projectHint(
            forDirectoryName: "-Users-alex-github-projekte-almusterfirma",
            knownProjects: ["musterfirma", "bi"],
            homeDirectory: home
        )
        #expect(hint == "almusterfirma") // falls back to the path guess
    }

    @Test("Known project inside a sub-folder session")
    func infix() {
        let hint = ClaudeCodeProjects.projectHint(
            forDirectoryName: "-Users-alex-github-projekte-dr-erika-muster-backend",
            knownProjects: ["Dr. Erika Muster", "alex"],
            homeDirectory: home
        )
        #expect(hint == "Dr. Erika Muster")
    }

    @Test("Worktree sessions map to the repository")
    func worktree() {
        let hint = ClaudeCodeProjects.projectHint(
            forDirectoryName: "-Users-alex-privacy-time-tracker--claude-worktrees-feature-x",
            knownProjects: ["privacy_time_tracker"],
            homeDirectory: home
        )
        #expect(hint == "privacy_time_tracker")
    }

    @Test("Guess strips home and container folders")
    func guesses() {
        func guess(_ dir: String, roots: [String] = []) -> String? {
            ClaudeCodeProjects.projectHint(forDirectoryName: dir, knownProjects: [], homeDirectory: home, projectRoots: roots)
        }
        #expect(guess("-Users-alex-privacy-time-tracker") == "privacy-time-tracker")
        #expect(guess("-Users-alex-Documents-Client-Meier") == "Client-Meier")
        #expect(guess("-Users-alex-agency") == "agency")
        #expect(guess("-Users-alex-Documents") == "Documents")
        #expect(guess("-Users-alex-Library-Application-Support-Claude-scratch") == nil)
        #expect(guess("-private-tmp-foo") == nil)
        #expect(guess("-Users-alex-Documents-Agency-Client-A", roots: ["/Users/alex/Documents/Agency"]) == "Client-A")
    }
}

@Suite("Claude Code activity scanner")
struct ClaudeCodeScannerTests {
    private func makeTree() throws -> (root: URL, now: Date) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tracker-system-tests-\(UUID().uuidString)", isDirectory: true)
        let now = Date()
        func file(_ relative: String, age: TimeInterval) throws {
            let url = root.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: Data())
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        }
        try file("-Users-me-alpha/s1.jsonl", age: 30)
        try file("-Users-me-alpha/old.jsonl", age: 86_400)
        try file("-Users-me-beta/s2.jsonl", age: 3_600)
        try file("-Users-me-beta/s2/subagents/agent-1.jsonl", age: 10)
        // Main transcript older than the 24 h look-back: sub-agents are not checked.
        try file("-Users-me-gamma/s3.jsonl", age: 25 * 3_600)
        try file("-Users-me-gamma/s3/subagents/agent-2.jsonl", age: 5)
        try file("-Users-me-delta/notes.txt", age: 1)
        try file("-Users-me-epsilon/s5.jsonl", age: 600)
        // Workflow agents write two levels below "subagents".
        try file("-Users-me-zeta/s6.jsonl", age: 3_600)
        try file("-Users-me-zeta/s6/subagents/workflows/wf_1/agent-3.jsonl", age: 20)
        // Deeper than the depth limit: ignored.
        try file("-Users-me-eta/s7.jsonl", age: 3_600)
        try file("-Users-me-eta/s7/subagents/a/b/c/agent-4.jsonl", age: 5)
        return (root, now)
    }

    @Test("Recently modified transcripts mark a project active (metadata only)")
    func activeProjects() throws {
        let (root, now) = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let scanner = ClaudeCodeActivityScanner(projectsDirectory: root)
        #expect(scanner.activeProjectDirectories(now: now, window: 90) == ["-Users-me-beta", "-Users-me-zeta", "-Users-me-alpha"])
        #expect(scanner.activeProjectDirectories(now: now, window: 900) ==
            ["-Users-me-beta", "-Users-me-zeta", "-Users-me-alpha", "-Users-me-epsilon"])
    }

    @Test("Missing directory yields no activity")
    func missing() {
        let scanner = ClaudeCodeActivityScanner(projectsDirectory: URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)"))
        #expect(scanner.activeProjectDirectories(now: Date(), window: 90).isEmpty)
    }

    @Test("Detector turns active directories into signals with project hints")
    func detectorSignals() throws {
        let (root, now) = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let detector = BackgroundWorkDetector(claudeProjectsDirectory: root, homeDirectory: "/Users/me")
        let input = BackgroundWorkDetector.Input(
            rules: [], claudeCodeActivityWindow: 90, knownProjects: ["Alpha"], projectRoots: [], now: now
        )
        let signals = detector.claudeCodeSignals(input)
        #expect(signals == [
            BackgroundWorkSignal(kind: .claudeCode, label: "Claude Code", projectHint: "beta"),
            BackgroundWorkSignal(kind: .claudeCode, label: "Claude Code", projectHint: "zeta"),
            BackgroundWorkSignal(kind: .claudeCode, label: "Claude Code", projectHint: "Alpha"),
        ])
    }
}
