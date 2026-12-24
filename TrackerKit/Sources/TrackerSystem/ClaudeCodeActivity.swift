import Foundation

/// Detects running Claude Code sessions from the *modification dates* of their transcript files in
/// `~/.claude/projects/<dir>/<session>.jsonl` (and `<session>/subagents/**/*.jsonl`, where sub-agents
/// and workflow agents write while the main transcript stays unchanged).
/// Only directory listings and file metadata are read – never the content of any file.
struct ClaudeCodeActivityScanner: Sendable {
    /// `~/.claude/projects`.
    let projectsDirectory: URL
    /// Sub-agent transcripts are only checked for sessions whose main transcript changed this recently
    /// (keeps the scan cheap as old sessions accumulate).
    var subagentLookback: TimeInterval = 24 * 60 * 60

    /// Default location in the user's home directory.
    static var defaultProjectsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("projects", isDirectory: true)
    }

    /// Names of the project directories with a transcript modified within `window`, most recent first.
    func activeProjectDirectories(now: Date, window: TimeInterval) -> [String] {
        let fileManager = FileManager.default
        guard let projects = try? fileManager.contentsOfDirectory(
            at: projectsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var active: [(name: String, modified: Date)] = []
        for project in projects where Self.isDirectory(project) {
            guard let latest = latestTranscriptChange(in: project, now: now) else { continue }
            let age = now.timeIntervalSince(latest)
            if age <= window {
                active.append((project.lastPathComponent, latest))
            }
        }
        return active.sorted { $0.modified > $1.modified }.map(\.name)
    }

    /// Latest modification date of any transcript of one project (future dates are clamped to `now`).
    func latestTranscriptChange(in project: URL, now: Date) -> Date? {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isDirectoryKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: project, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return nil }

        var latest: Date?
        var sessionDates: [String: Date] = [:]
        var sessionDirectories: [URL] = []
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                sessionDirectories.append(entry)
                continue
            }
            guard entry.pathExtension == "jsonl", let modified = values?.contentModificationDate else { continue }
            let clamped = min(modified, now)
            sessionDates[entry.deletingPathExtension().lastPathComponent] = clamped
            latest = max(latest ?? clamped, clamped)
        }

        for directory in sessionDirectories {
            guard let main = sessionDates[directory.lastPathComponent],
                  now.timeIntervalSince(main) <= subagentLookback,
                  let modified = latestSubagentChange(in: directory)
            else { continue }
            let clamped = min(modified, now)
            latest = max(latest ?? clamped, clamped)
        }
        return latest
    }

    /// Latest modification date of `<session>/subagents/**/*.jsonl` (sub-agents and workflow agents),
    /// at most `maxSubagentDepth` levels deep.
    private func latestSubagentChange(in sessionDirectory: URL) -> Date? {
        let subagents = sessionDirectory.appendingPathComponent("subagents", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: subagents,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return nil }
        var latest: Date?
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey])
            if values?.isDirectory == true {
                if enumerator.level >= Self.maxSubagentDepth { enumerator.skipDescendants() }
                continue
            }
            guard url.pathExtension == "jsonl", let modified = values?.contentModificationDate else { continue }
            latest = max(latest ?? modified, modified)
        }
        return latest
    }

    /// `subagents/<file>` is level 1, `subagents/workflows/<wf>/<file>` level 3.
    static let maxSubagentDepth = 3

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }
}

/// Maps Claude Code project directory names back to project names. Pure, unit-tested.
enum ClaudeCodeProjects {
    /// Folder names that are containers, not projects ("~/Documents/<project>", "~/github/<project>").
    static let containerFolders: Set<String> = [
        "documents", "dokumente", "desktop", "schreibtisch", "developer", "projects", "projekte",
        "project", "projekt", "code", "src", "source", "repos", "repositories", "github", "gitlab",
        "git", "workspace", "workspaces", "dev", "work", "arbeit", "sites", "experiments",
    ]

    /// Claude Code's directory naming: every UTF-16 code unit that is not an ASCII letter or digit
    /// becomes "-" (`/Users/alex/privacy_time_tracker` → `-Users-alex-privacy-time-tracker`).
    static func sanitize(_ path: String) -> String {
        var result = ""
        result.reserveCapacity(path.utf16.count)
        for unit in path.utf16 {
            if let scalar = Unicode.Scalar(unit), scalar.isASCII,
               ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar) {
                result.unicodeScalars.append(scalar)
            } else {
                result.append("-")
            }
        }
        return result
    }

    /// Lower-cased, sanitized, runs of "-" collapsed, no leading/trailing "-". Used for comparisons.
    static func matchKey(_ string: String) -> String {
        collapsed(sanitize(string)).lowercased()
    }

    /// Best project hint for a Claude Code project directory name:
    /// 1. a known project whose name ends the directory path (case-insensitive suffix match after
    ///    sanitizing both, longest name wins), else one that appears as a whole path segment run;
    /// 2. otherwise a guess from the path: below a configured project root, or below the home
    ///    folder with container folders ("Documents", "github" …) removed.
    static func projectHint(
        forDirectoryName directoryName: String,
        knownProjects: [String],
        homeDirectory: String,
        projectRoots: [String] = []
    ) -> String? {
        let base = stripWorktreeSuffix(directoryName)
        let dirKey = matchKey(base)
        guard !dirKey.isEmpty else { return nil }
        let homeKey = matchKey(homeDirectory)
        let relativeKey = (!homeKey.isEmpty && dirKey.hasPrefix(homeKey + "-"))
            ? String(dirKey.dropFirst(homeKey.count + 1))
            : dirKey

        var best: (name: String, score: Int)?
        for project in knownProjects {
            let key = matchKey(project)
            guard key.count >= 3 else { continue }
            let score: Int
            if relativeKey == key || relativeKey.hasSuffix("-" + key) {
                score = 100_000 + key.count
            } else if relativeKey.hasPrefix(key + "-") || relativeKey.contains("-" + key + "-") {
                score = key.count
            } else {
                continue
            }
            if score > (best?.score ?? 0) {
                best = (project, score)
            }
        }
        if let best { return best.name }
        return guessProjectName(base, homeDirectory: homeDirectory, projectRoots: projectRoots)
    }

    /// Path-based guess. Separators cannot be recovered, so the result uses "-" between words.
    static func guessProjectName(_ directoryName: String, homeDirectory: String, projectRoots: [String]) -> String? {
        let dir = collapsed(directoryName)
        let lowerDir = dir.lowercased()

        let roots = projectRoots
            .map { collapsed(sanitize(($0 as NSString).expandingTildeInPath)) }
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }
        for root in roots where lowerDir.hasPrefix(root.lowercased() + "-") {
            let remainder = String(dir.dropFirst(root.count + 1))
            return remainder.isEmpty ? nil : remainder
        }

        let home = collapsed(sanitize(homeDirectory))
        guard !home.isEmpty, lowerDir.hasPrefix(home.lowercased() + "-") else { return nil }
        var tokens = dir.dropFirst(home.count + 1).split(separator: "-").map(String.init)
        if tokens.first?.lowercased() == "library" { return nil }
        while tokens.count > 1, containerFolders.contains(tokens[0].lowercased()) {
            tokens.removeFirst()
        }
        let guess = tokens.joined(separator: "-")
        return guess.isEmpty ? nil : guess
    }

    /// Worktrees live in `<repo>/.claude/worktrees/<name>` → "...-repo--claude-worktrees-name".
    static func stripWorktreeSuffix(_ directoryName: String) -> String {
        guard let range = directoryName.range(of: "--claude-worktrees-") else { return directoryName }
        return String(directoryName[..<range.lowerBound])
    }

    private static func collapsed(_ string: String) -> String {
        string.split(separator: "-").joined(separator: "-")
    }
}
