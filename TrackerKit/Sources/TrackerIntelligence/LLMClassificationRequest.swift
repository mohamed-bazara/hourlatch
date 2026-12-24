import Foundation
import TrackerCore

/// A project the model may choose from: name, area and – shortened – the user's description and keywords.
public struct KnownProject: Sendable, Equatable, Hashable {
    public var name: String
    /// "Agency", "Products" … or nil (legacy).
    public var organization: String?
    /// The project's area (database ID) and its name for the prompt.
    public var areaID: Int64?
    public var areaName: String?
    /// The user's description (≤ ``LLMClassificationRequest/Limits/projectNotes`` characters).
    public var notes: String?
    /// A few keywords (≤ ``LLMClassificationRequest/Limits/projectKeywords``).
    public var keywords: [String]

    public init(
        name: String,
        organization: String? = nil,
        areaID: Int64? = nil,
        areaName: String? = nil,
        notes: String? = nil,
        keywords: [String] = []
    ) {
        self.name = name
        self.organization = organization
        self.areaID = areaID
        self.areaName = areaName
        self.notes = notes
        self.keywords = keywords
    }
}

/// An area the model may choose from.
public struct KnownArea: Sendable, Equatable, Hashable {
    public var id: Int64
    public var name: String
    /// `.work` or `.personal`.
    public var kind: Scope
    public var productivity: Productivity

    public init(id: Int64, name: String, kind: Scope, productivity: Productivity) {
        self.id = id
        self.name = name
        self.kind = kind
        self.productivity = productivity
    }
}

/// Everything the local model sees about one screen context. Lives in RAM only.
///
/// Build it with ``make(window:features:ocrText:recent:projects:learnedHints:settings:)``, which
/// enforces the privacy gate and truncates every field. Never log or persist a request.
public struct LLMClassificationRequest: Sendable, Equatable {
    public var appName: String
    public var bundleID: String
    /// Normalized window or tab title.
    public var windowTitle: String?
    /// Host of the active tab, e.g. "mail.google.com" (falls back to the registrable domain).
    public var domain: String?
    /// URL path only – never query or fragment.
    public var urlPath: String?
    public var searchQuery: String?
    /// File name of the focused document – never the full path.
    public var documentName: String?
    /// Work/private as derived from the browser profile or account rules.
    public var profileScope: Scope?
    /// Organization of the browser profile or account ("Agency", "Products").
    public var profileOrganization: String?
    /// Visible text of the window (≤ ``Limits/ocrExcerpt`` characters).
    public var ocrExcerpt: String?
    /// Short lines such as "VS Code · project client-x · 4 min ago", newest first.
    public var recentContext: [String]
    public var knownProjects: [KnownProject]
    /// The user's active areas.
    public var knownAreas: [KnownArea]
    /// Learned keywords, e.g. "Domain heise.de → Distraction".
    public var learnedHints: [String]
    /// Catch-all project for unclear work research (`TrackerSettings.fallbackProjectName`).
    public var fallbackProjectName: String
    /// Organization used for work without a known project (`TrackerSettings.defaultWorkOrganization`).
    public var defaultWorkOrganization: String

    /// Field limits (characters / items).
    public enum Limits {
        public static let title = 200
        public static let domain = 100
        public static let urlPath = 120
        public static let searchQuery = 100
        public static let documentName = 100
        public static let ocrExcerpt = 1500
        public static let recentLine = 80
        public static let recentCount = 5
        public static let projectName = 60
        public static let projectCount = 25
        public static let projectNotes = 80
        public static let projectKeywords = 3
        public static let areaName = 40
        public static let areaCount = 12
        public static let hint = 100
        public static let hintCount = 10
    }

    public init(
        appName: String,
        bundleID: String,
        windowTitle: String? = nil,
        domain: String? = nil,
        urlPath: String? = nil,
        searchQuery: String? = nil,
        documentName: String? = nil,
        profileScope: Scope? = nil,
        profileOrganization: String? = nil,
        ocrExcerpt: String? = nil,
        recentContext: [String] = [],
        knownProjects: [KnownProject] = [],
        knownAreas: [KnownArea] = [],
        learnedHints: [String] = [],
        fallbackProjectName: String = "Other",
        defaultWorkOrganization: String = "Agency"
    ) {
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.domain = domain
        self.urlPath = urlPath
        self.searchQuery = searchQuery
        self.documentName = documentName
        self.profileScope = profileScope
        self.profileOrganization = profileOrganization
        self.ocrExcerpt = ocrExcerpt
        self.recentContext = recentContext
        self.knownProjects = knownProjects
        self.knownAreas = knownAreas
        self.learnedHints = learnedHints
        self.fallbackProjectName = fallbackProjectName
        self.defaultWorkOrganization = defaultWorkOrganization
    }

    /// Builds a request from a raw observation.
    ///
    /// Returns `nil` when the context must not reach the model: privacy zone, private/incognito
    /// window, withheld or pending browser content (`ContentAccessPolicy.mayReadDetails`), a browser
    /// window without a known host (fail closed: it could be a banking page) or `settings.llmEnabled == false`.
    /// Truncates every field; the document becomes its file name and the URL its path.
    public static func make(
        window: WindowSnapshot,
        features: ContextFeatures,
        ocrText: String?,
        recent: [String],
        projects: [Project],
        areas: [Area] = [],
        learnedHints: [String],
        settings: TrackerSettings
    ) -> LLMClassificationRequest? {
        guard settings.llmEnabled,
              ContentAccessPolicy.mayReadDetails(window: window, settings: settings),
              !(features.isBrowser && features.host == nil),
              !settings.privacyZones.containsHost(features.host),
              !settings.privacyZones.containsHost(features.domain)
        else { return nil }

        let profile = profileContext(features: features, window: window, settings: settings)
        let title = features.normalizedTitle ?? window.tabTitle ?? window.windowTitle
        let host = features.host ?? features.domain ?? PrivacyZones.host(of: window.url)
        let knownAreas = knownAreas(from: areas)

        return LLMClassificationRequest(
            appName: truncate(window.appName, to: 80) ?? window.bundleID,
            bundleID: window.bundleID,
            windowTitle: truncate(title, to: Limits.title),
            domain: truncate(host, to: Limits.domain),
            urlPath: truncate(urlPath(of: window.url), to: Limits.urlPath),
            searchQuery: truncate(features.searchQuery, to: Limits.searchQuery),
            documentName: truncate(fileName(of: window.documentPath), to: Limits.documentName),
            profileScope: profile.scope,
            profileOrganization: profile.organization,
            ocrExcerpt: truncate(ocrText, to: Limits.ocrExcerpt),
            recentContext: recent.prefix(Limits.recentCount).compactMap { truncate($0, to: Limits.recentLine) },
            knownProjects: knownProjects(from: projects, areas: knownAreas, fallbackProjectName: settings.fallbackProjectName),
            knownAreas: knownAreas,
            learnedHints: learnedHints.prefix(Limits.hintCount).compactMap { truncate($0, to: Limits.hint) },
            fallbackProjectName: settings.fallbackProjectName,
            defaultWorkOrganization: settings.defaultWorkOrganization
        )
    }

    /// The same request with less context, used after a context-window overflow.
    func compacted() -> LLMClassificationRequest {
        var copy = self
        copy.ocrExcerpt = nil
        copy.recentContext = Array(recentContext.prefix(3))
        copy.knownProjects = knownProjects.prefix(10).map { project in
            var short = project
            short.notes = nil
            short.keywords = []
            return short
        }
        copy.learnedHints = Array(learnedHints.prefix(5))
        return copy
    }
}

// MARK: - Field helpers

extension LLMClassificationRequest {
    /// Collapses whitespace, trims and cuts to `limit` characters. Empty → nil.
    static func truncate(_ value: String?, to limit: Int) -> String? {
        guard let value else { return nil }
        let collapsed = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return collapsed.count > limit ? String(collapsed.prefix(limit)) : collapsed
    }

    /// Path component of a URL without query and fragment. "/" and empty paths → nil.
    static func urlPath(of urlString: String?) -> String? {
        guard let urlString, let components = URLComponents(string: urlString) else { return nil }
        let path = components.path
        return path.isEmpty || path == "/" ? nil : path
    }

    /// Last path component of a file path or file URL.
    static func fileName(of path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        let name: String
        if path.hasPrefix("file://"), let url = URL(string: path) {
            name = url.lastPathComponent
        } else {
            name = (path as NSString).lastPathComponent
        }
        return name.isEmpty || name == "/" ? nil : name
    }

    /// Scope/organization from the browser profile, else from the account e-mail (the address itself is not passed on).
    static func profileContext(
        features: ContextFeatures,
        window: WindowSnapshot,
        settings: TrackerSettings
    ) -> (scope: Scope?, organization: String?) {
        if let profile = features.browserProfile ?? window.browserProfile,
           let rule = settings.browserProfiles.first(where: { profile.localizedCaseInsensitiveContains($0.profileName) }) {
            return (rule.scope, rule.organization)
        }
        if let email = features.accountEmail?.lowercased(),
           let rule = settings.accountRules.first(where: { matches(email: email, pattern: $0.emailPattern) }) {
            return (rule.scope, rule.organization)
        }
        return (nil, nil)
    }

    private static func matches(email: String, pattern: String) -> Bool {
        let pattern = pattern.lowercased()
        return pattern.hasPrefix("@") ? email.hasSuffix(pattern) : email == pattern
    }

    /// Active projects; a project whose area is archived or unknown is listed without area. Of the
    /// areas' catch-all projects only the fallback project is listed: for the others the area name is enough.
    private static func knownProjects(from projects: [Project], areas: [KnownArea], fallbackProjectName: String) -> [KnownProject] {
        var seen = Set<String>()
        var result: [KnownProject] = []
        for project in projects where !project.isArchived {
            if project.isCatchAll, project.name.caseInsensitiveCompare(fallbackProjectName) != .orderedSame { continue }
            guard let name = truncate(project.name, to: Limits.projectName),
                  seen.insert(name.lowercased()).inserted else { continue }
            let area = project.areaID.flatMap { id in areas.first { $0.id == id } }
            let keywords = project.keywords
                .compactMap { truncate($0, to: Limits.projectName) }
                .prefix(Limits.projectKeywords)
            result.append(KnownProject(
                name: name,
                organization: project.organization,
                areaID: area?.id,
                areaName: area?.name,
                notes: truncate(project.notes, to: Limits.projectNotes),
                keywords: Array(keywords)
            ))
            if result.count == Limits.projectCount { break }
        }
        return result
    }

    /// Active areas with an ID, in the user's order.
    private static func knownAreas(from areas: [Area]) -> [KnownArea] {
        var seen = Set<String>()
        return areas
            .filter { !$0.isArchived && $0.id != nil }
            .sorted { $0.sortOrder < $1.sortOrder }
            .compactMap { area -> KnownArea? in
                guard let id = area.id, let name = truncate(area.name, to: Limits.areaName),
                      seen.insert(name.lowercased()).inserted else { return nil }
                return KnownArea(id: id, name: name, kind: area.kind == .work ? .work : .personal,
                                 productivity: area.productivity)
            }
            .prefix(Limits.areaCount)
            .map { $0 }
    }
}
