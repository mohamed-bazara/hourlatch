import Foundation
import TrackerCore

/// Finds known projects (by name or keyword) as whole words in a title, and maps folder hints, domains and
/// calendar event titles to projects.
/// Terms are case- and diacritic-folded once at init; each title is folded once per lookup.
struct KnownProjectMatcher: Sendable {
    /// Shorter terms are ignored – too many false positives.
    static let minimumTermLength = 3

    private struct Term: Sendable {
        let folded: String
        let projectName: String
    }

    /// Longest terms first, so the most specific project wins.
    private let terms: [Term]
    /// Folded name, keyword or folder name → project (for hint canonicalization).
    private let projectsByKey: [String: Project]
    /// Lowercased registrable domain or host → project (entries without a path).
    private let projectsByDomain: [String: Project]
    /// Entries with a path ("github.com/agency"): host + path prefix, longest prefix first.
    private let pathEntries: [(host: String, pathPrefix: String, project: Project)]
    /// Folded calendar keywords and project names, longest first.
    private let calendarTerms: [(folded: String, project: Project)]

    init(projects: [Project]) {
        let active = projects.filter { !$0.isArchived }
        var terms: [Term] = []
        var byKey: [String: Project] = [:]

        func add(_ raw: String, for project: Project) {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            let folded = Self.fold(text)
            if byKey[folded] == nil { byKey[folded] = project }
            if text.count >= Self.minimumTermLength { terms.append(Term(folded: folded, projectName: project.name)) }
        }
        // Names first so a project's own name beats another project's keyword.
        for project in active where !project.isCatchAll { add(project.name, for: project) }
        // "Other" in a title means nothing; the name of a catch-all only maps exact references to it.
        for project in active where project.isCatchAll {
            let folded = Self.fold(project.name)
            if byKey[folded] == nil { byKey[folded] = project }
        }
        for project in active { project.keywords.forEach { add($0, for: project) } }
        // Folder names (not paths) canonicalize folder hints, but are not searched in titles.
        for project in active {
            for folder in project.folders where !PathProjectResolver.isPath(folder) {
                let folded = Self.fold(folder.trimmingCharacters(in: .whitespacesAndNewlines))
                if !folded.isEmpty, byKey[folded] == nil { byKey[folded] = project }
            }
        }

        var byDomain: [String: Project] = [:]
        var paths: [(host: String, pathPrefix: String, project: Project)] = []
        for project in active {
            for raw in project.domains {
                guard let domain = Self.normalizedDomain(raw) else { continue }
                if let path = Self.pathPrefix(raw) {
                    // A path-qualified entry only matches that path, never the whole host.
                    paths.append((domain, path, project))
                } else if byDomain[domain] == nil {
                    byDomain[domain] = project
                }
            }
        }
        self.projectsByDomain = byDomain
        self.pathEntries = paths.enumerated()
            .sorted { lhs, rhs in
                lhs.element.pathPrefix.count != rhs.element.pathPrefix.count
                    ? lhs.element.pathPrefix.count > rhs.element.pathPrefix.count
                    : lhs.offset < rhs.offset
            }
            .map(\.element)

        var calendar: [(folded: String, project: Project)] = []
        for project in active {
            for raw in project.calendarKeywords + (project.isCatchAll ? [] : [project.name]) {
                let folded = Self.fold(raw.trimmingCharacters(in: .whitespacesAndNewlines))
                if folded.count >= Self.minimumTermLength { calendar.append((folded, project)) }
            }
        }
        self.calendarTerms = calendar.enumerated()
            .sorted { lhs, rhs in
                lhs.element.folded.count != rhs.element.folded.count
                    ? lhs.element.folded.count > rhs.element.folded.count
                    : lhs.offset < rhs.offset
            }
            .map(\.element)

        // Stable sort: longest first, otherwise insertion order.
        self.terms = terms.enumerated()
            .sorted { lhs, rhs in
                lhs.element.folded.count != rhs.element.folded.count
                    ? lhs.element.folded.count > rhs.element.folded.count
                    : lhs.offset < rhs.offset
            }
            .map(\.element)
        self.projectsByKey = byKey
    }

    var isEmpty: Bool { terms.isEmpty }

    /// Name of the first project whose name or keyword appears as a whole word in the text.
    func projectName(in text: String) -> String? {
        let folded = Self.fold(text)
        return terms.first { Self.containsWholeWord($0.folded, in: folded) }?.projectName
    }

    /// The project whose name, keyword or folder name is one of the folders in a path (deepest folder first,
    /// whole component only – "mbau" matches ".../Kunden/mbau/angebot.docx", "mbau-alt" does not).
    func project(inFolders components: [String]) -> Project? {
        guard !projectsByKey.isEmpty else { return nil }
        for component in components.reversed() where component.count >= Self.minimumTermLength {
            if let project = project(forHint: component) { return project }
        }
        return nil
    }

    /// The project a folder hint refers to (exact name or keyword, case- and diacritic-insensitive).
    func project(forHint hint: String) -> Project? {
        projectsByKey[Self.fold(hint.trimmingCharacters(in: .whitespacesAndNewlines))]
    }

    /// The project a host or registrable domain belongs to ("app.client.com" matches the domain "client.com").
    /// Entries with a path ("github.com/agency") match only URLs below that path (whole path components).
    func project(forHost host: String?, path: String? = nil) -> Project? {
        guard let normalizedHost = host.flatMap(Self.normalizedDomain) else { return nil }
        if let path = path.map({ $0.lowercased() }), !pathEntries.isEmpty {
            let match = pathEntries.first { entry in
                (normalizedHost == entry.host || normalizedHost.hasSuffix("." + entry.host))
                    && (path == entry.pathPrefix || path.hasPrefix(entry.pathPrefix + "/"))
            }
            if let match { return match.project }
        }
        guard !projectsByDomain.isEmpty else { return nil }
        var candidate = normalizedHost
        while true {
            if let project = projectsByDomain[candidate] { return project }
            guard let dot = candidate.firstIndex(of: "."), candidate[candidate.index(after: dot)...].contains(".") else {
                return nil
            }
            candidate = String(candidate[candidate.index(after: dot)...])
        }
    }

    /// The project whose calendar keyword (or name) appears as a whole word in a calendar event title.
    func project(forCalendarTitle title: String?) -> Project? {
        guard let title, !calendarTerms.isEmpty else { return nil }
        let folded = Self.fold(title)
        return calendarTerms.first { Self.containsWholeWord($0.folded, in: folded) }?.project
    }

    /// Lowercased host without scheme, path and "www."; nil if empty.
    static func normalizedDomain(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let range = value.range(of: "://") { value = String(value[range.upperBound...]) }
        if let slash = value.firstIndex(of: "/") { value = String(value[..<slash]) }
        if value.hasPrefix("www.") { value = String(value.dropFirst(4)) }
        while value.hasPrefix(".") { value.removeFirst() }
        return value.isEmpty ? nil : value
    }

    /// Lowercased path of a domain entry without trailing "/", query and fragment; nil if there is none
    /// ("github.com/Agency/" → "/agency", "client.com/" → nil).
    static func pathPrefix(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let range = value.range(of: "://") { value = String(value[range.upperBound...]) }
        guard let slash = value.firstIndex(of: "/") else { return nil }
        var path = String(value[slash...])
        if let end = path.firstIndex(where: { $0 == "?" || $0 == "#" }) { path = String(path[..<end]) }
        while path.hasSuffix("/") { path.removeLast() }
        return path.isEmpty ? nil : path
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Whole-word search in already folded strings ("acme" matches "acme – angebot", not "acmeco").
    static func containsWholeWord(_ term: String, in text: String) -> Bool {
        var searchStart = text.startIndex
        while searchStart < text.endIndex, let range = text.range(of: term, range: searchStart..<text.endIndex) {
            let startsWord = range.lowerBound == text.startIndex || !isWordCharacter(text[text.index(before: range.lowerBound)])
            let endsWord = range.upperBound == text.endIndex || !isWordCharacter(text[range.upperBound])
            if startsWord && endsWord { return true }
            searchStart = text.index(after: range.lowerBound)
        }
        return false
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }
}
