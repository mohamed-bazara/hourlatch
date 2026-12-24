import Foundation

/// What a rule looks at. All comparisons are case-insensitive.
public enum RuleMatcher: Sendable, Equatable, Hashable, Codable {
    case bundleID(String)
    case appName(String)
    /// Matches the domain and all its subdomains ("google.com" matches "mail.google.com").
    case domain(String)
    /// Exact host ("mail.google.com").
    case host(String)
    /// Project folder / workspace / repo name.
    case projectHint(String)
    /// Substring of the normalized title.
    case titleKeyword(String)
    case browserProfile(String)
    case accountEmail(String)
}

public enum RuleOrigin: String, Codable, Sendable, CaseIterable {
    case builtIn
    case user
    /// Created automatically from a correction in the review.
    case learned
}

/// "If <matcher> then set <fields>". Nil fields leave the value from earlier stages untouched.
public struct ClassificationRule: Sendable, Equatable, Hashable, Identifiable, Codable {
    public var id: Int64?
    public var matcher: RuleMatcher
    /// Optional second condition, e.g. domain "google.com" + profile "Alex".
    public var andMatcher: RuleMatcher?
    public var categoryID: String?
    public var scope: Scope?
    public var projectName: String?
    public var organization: String?
    /// Target area; `nil` leaves the area from earlier stages untouched.
    public var areaID: Int64?
    public var activityType: ActivityType?
    /// Mark results of this rule for the evening review.
    public var needsReview: Bool?
    /// Higher wins.
    public var priority: Int
    public var origin: RuleOrigin
    public var hitCount: Int
    public var createdAt: Date

    public init(
        id: Int64? = nil,
        matcher: RuleMatcher,
        andMatcher: RuleMatcher? = nil,
        categoryID: String? = nil,
        scope: Scope? = nil,
        projectName: String? = nil,
        organization: String? = nil,
        areaID: Int64? = nil,
        activityType: ActivityType? = nil,
        needsReview: Bool? = nil,
        priority: Int = 0,
        origin: RuleOrigin,
        hitCount: Int = 0,
        createdAt: Date
    ) {
        self.id = id
        self.matcher = matcher
        self.andMatcher = andMatcher
        self.categoryID = categoryID
        self.scope = scope
        self.projectName = projectName
        self.organization = organization
        self.areaID = areaID
        self.activityType = activityType
        self.needsReview = needsReview
        self.priority = priority
        self.origin = origin
        self.hitCount = hitCount
        self.createdAt = createdAt
    }
}
