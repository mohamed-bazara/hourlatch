import Foundation

/// Result of classifying one screen context.
public struct Classification: Sendable, Equatable, Hashable, Codable {
    public var categoryID: String
    public var scope: Scope
    public var projectName: String?
    /// "Agency", "Products", … nil for private things. Legacy: ``areaID`` is the source of truth.
    public var organization: String?
    /// The area ("Area") this belongs to; `nil` = "Unassigned".
    public var areaID: Int64?
    public var activityType: ActivityType
    /// 0 … 1
    public var confidence: Double
    public var source: ClassificationSource
    /// Short sanitized topic, e.g. "Research: solar storage". Stored permanently on the segment
    /// (via ``TopicSanitizer/persistent(_:)``, at most 5 words); a nil topic never erases a stored one.
    public var topic: String?
    /// Shown in the evening review ("Was … really work?").
    public var needsReview: Bool
    public var isPrivacyZone: Bool
    /// Set only by a manual review ("that was a break"). The time model uses it as-is and skips its thresholds.
    public var stateOverride: TimeState?

    public init(
        categoryID: String,
        scope: Scope,
        projectName: String? = nil,
        organization: String? = nil,
        areaID: Int64? = nil,
        activityType: ActivityType = .other,
        confidence: Double,
        source: ClassificationSource,
        topic: String? = nil,
        needsReview: Bool = false,
        isPrivacyZone: Bool = false,
        stateOverride: TimeState? = nil
    ) {
        self.stateOverride = stateOverride
        self.categoryID = categoryID
        self.scope = scope
        self.projectName = projectName
        self.organization = organization
        self.areaID = areaID
        self.activityType = activityType
        self.confidence = confidence
        self.source = source
        self.topic = topic
        self.needsReview = needsReview
        self.isPrivacyZone = isPrivacyZone
    }

    /// Productivity of the category.
    public var productivity: Productivity {
        BuiltInCategory.definition(for: categoryID).productivity
    }

    /// Confidence below which the LLM is asked (docs/09, section 3, step 6).
    public static let llmEscalationThreshold = 0.6
}

/// Outcome of the evening review / a manual correction.
public enum ReviewVerdict: String, Codable, Sendable, CaseIterable {
    case work
    case distraction
    case pause
    case personal
}

// MARK: - Persisted segment

/// A stretch of time with one unchanged screen context. Long-term data.
public struct ActivitySegment: Sendable, Equatable, Identifiable, Codable {
    public var id: Int64?
    public var start: Date
    public var end: Date
    public var bundleID: String
    public var appName: String
    /// Registrable domain only (never the full URL).
    public var domain: String?
    public var classification: Classification
    /// Set when the user reviewed/corrected this segment.
    public var reviewed: Bool
    /// Only loaded when requested and still within `detailRetention`.
    public var detail: SegmentDetail?

    public init(
        id: Int64? = nil,
        start: Date,
        end: Date,
        bundleID: String,
        appName: String,
        domain: String?,
        classification: Classification,
        reviewed: Bool = false,
        detail: SegmentDetail? = nil
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.bundleID = bundleID
        self.appName = appName
        self.domain = domain
        self.classification = classification
        self.reviewed = reviewed
        self.detail = detail
    }

    public var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }
}

/// Details of a segment. Deleted after `TrackerSettings.detailRetention` (24 h). Never in backups or exports.
public struct SegmentDetail: Sendable, Equatable, Codable {
    public var windowTitle: String?
    public var url: String?
    public var documentPath: String?
    public var topic: String?
    public var createdAt: Date

    public init(windowTitle: String?, url: String?, documentPath: String?, topic: String?, createdAt: Date) {
        self.windowTitle = windowTitle
        self.url = url
        self.documentPath = documentPath
        self.topic = topic
        self.createdAt = createdAt
    }
}

// MARK: - Presence intervals

/// Facts about presence that are recorded independently of the frontmost app.
/// The time model combines them with segments; thresholds are applied later, so they can change retroactively.
public enum PresenceKind: String, Codable, Sendable, CaseIterable {
    /// No input. `start` = time of last input.
    case idle
    case locked
    case asleep
    case meeting
    case backgroundWork
}

public struct PresenceInterval: Sendable, Equatable, Identifiable, Codable {
    public var id: Int64?
    public var kind: PresenceKind
    public var start: Date
    public var end: Date
    /// e.g. "Claude Code" for backgroundWork, never content.
    public var label: String?

    public init(id: Int64? = nil, kind: PresenceKind, start: Date, end: Date, label: String? = nil) {
        self.id = id
        self.kind = kind
        self.start = start
        self.end = end
        self.label = label
    }

    public var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }
}

// MARK: - Projects

public struct Project: Sendable, Equatable, Hashable, Identifiable, Codable {
    public var id: Int64?
    /// Unique, usually the folder/client name.
    public var name: String
    /// Legacy, kept readable for compatibility. ``areaID`` is the source of truth.
    public var organization: String?
    /// The area the project belongs to.
    public var areaID: Int64?
    /// Own color; `nil` = the area's color.
    public var colorHex: String?
    /// Extra keywords that map titles/paths to this project.
    public var keywords: [String]
    /// Folder / workspace / repository names that belong to this project.
    public var folders: [String]
    /// Registrable domains that belong to this project.
    public var domains: [String]
    /// Calendar event keywords that belong to this project.
    public var calendarKeywords: [String]
    /// Free description for the local AI prompt.
    public var notes: String?
    public var isArchived: Bool
    /// The area's fixed catch-all: time assigned to the area without a specific project belongs here. Every area
    /// has exactly one, maintained by storage; it cannot be renamed, moved, archived or deleted.
    public var isCatchAll: Bool
    public var createdAt: Date

    /// Display name of every area's catch-all project.
    public static let catchAllName = "Other"
    /// Stored name in databases created while the app was German; still recognized, never written.
    public static let legacyCatchAllName = "Sonstiges"

    /// Name for the user. Catch-alls are stored under unique names ("Other Products") but all shown as
    /// "Other" – the area is always shown next to them.
    public var displayName: String { isCatchAll ? Self.catchAllName : name }

    /// Order in lists: by name, the catch-all last.
    public static func displayOrder(_ lhs: Project, _ rhs: Project) -> Bool {
        if lhs.isCatchAll != rhs.isCatchAll { return rhs.isCatchAll }
        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }

    public init(
        id: Int64? = nil,
        name: String,
        organization: String? = nil,
        areaID: Int64? = nil,
        colorHex: String? = nil,
        keywords: [String] = [],
        folders: [String] = [],
        domains: [String] = [],
        calendarKeywords: [String] = [],
        notes: String? = nil,
        isArchived: Bool = false,
        isCatchAll: Bool = false,
        createdAt: Date
    ) {
        self.id = id
        self.name = name
        self.organization = organization
        self.areaID = areaID
        self.colorHex = colorHex
        self.keywords = keywords
        self.folders = folders
        self.domains = domains
        self.calendarKeywords = calendarKeywords
        self.notes = notes
        self.isArchived = isArchived
        self.isCatchAll = isCatchAll
        self.createdAt = createdAt
    }
}
