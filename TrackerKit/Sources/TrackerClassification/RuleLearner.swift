import Foundation
import TrackerCore

/// Turns review corrections into learned rules (docs/09, section 3, "Evening review").
///
/// Conservative and anonymized: rules only use folder names, registrable domains, browser profiles and
/// bundle IDs – never titles, search queries or e-mail addresses – and never carry a `stateOverride`.
public enum RuleLearner {
    /// Learned rules with a profile condition are evaluated before plain ones.
    public static let profileSpecificPriority = 10
    public static let defaultPriority = 0

    /// Domains whose content varies too much to learn from one correction
    /// (search engines, Google services, AI chats, code hosting, big platforms, localhost).
    public static let genericDomains: Set<String> = [
        "localhost", "youtube.com", "youtu.be", "wikipedia.org", "wikimedia.org", "wiktionary.org",
        "bing.com", "duckduckgo.com", "ecosia.org", "brave.com", "startpage.com", "yahoo.com",
        "perplexity.ai", "chatgpt.com", "openai.com", "claude.ai", "github.com", "gitlab.com", "stackoverflow.com",
        "live.com", "office.com", "microsoft.com", "apple.com", "icloud.com", "amazon.com", "amazon.de",
    ]

    /// Activity types that depend on the time of day (meeting prep/follow-up) are never learned.
    static let learnableActivities: Set<ActivityType> = [
        .implementation, .meeting, .communication, .research, .planning, .admin, .learning, .consumption,
    ]

    /// Built-in rules, used to skip contexts the defaults already decide (distractions, research, known apps).
    static let defaultIndex = BuiltInRuleIndex(rules: BuiltInRules.all(createdAt: Date(timeIntervalSince1970: 0)))

    /// Rules learned from one correction (origin `.learned`, no database ID).
    /// - Parameters:
    ///   - segment: the corrected segment (its classification is the state before the correction).
    ///   - features: the segment's features, if still known (nil after the 24 h detail retention).
    ///   - corrected: the classification chosen by the user, e.g. from `classification(for:base:settings:)`.
    /// - Returns: at most one rule: folder → project, domain (+ profile) → classification, or app → classification.
    public static func rules(
        from segment: ActivitySegment,
        features: ContextFeatures?,
        corrected: Classification,
        now: Date
    ) -> [ClassificationRule] {
        guard !segment.classification.isPrivacyZone, !corrected.isPrivacyZone else { return [] }
        let content = LearnedContent(corrected)
        let bundleID = features?.bundleID ?? segment.bundleID
        let isBrowser = features?.isBrowser ?? AppCatalog.isBrowser(bundleID: bundleID)

        // (a) Folder / repository name → project (only where hints come from folders, not from titles).
        if let hint = features?.projectHint.flatMap(sanitizedHint), !isBrowser {
            guard learnsFromFolders(bundleID: bundleID, category: segment.classification.categoryID) else { return [] }
            let projectChanged = corrected.projectName.map { $0.caseInsensitiveCompare(hint) != .orderedSame } ?? true
            let assignmentChanged = corrected.scope != segment.classification.scope
                || corrected.organization != segment.classification.organization
                || (content.areaID != nil && content.areaID != segment.classification.areaID)
            guard projectChanged || assignmentChanged else { return [] }
            return [
                ClassificationRule(
                    matcher: .projectHint(hint),
                    scope: content.scope,
                    projectName: content.projectName,
                    organization: content.organization,
                    areaID: content.areaID,
                    priority: defaultPriority,
                    origin: .learned,
                    createdAt: now
                ),
            ]
        }

        // (b) Browser: registrable domain, optionally only for this profile.
        if isBrowser {
            guard features?.isLocalhost != true,
                  let domain = (features?.domain ?? segment.domain).flatMap(RuleMatcher.normalizedDomain),
                  !isGenericDomain(domain)
            else { return [] }
            let profile = features?.browserProfile?.trimmingCharacters(in: .whitespacesAndNewlines)
            let profileMatter = profile.flatMap { !$0.isEmpty && !content.isProfileIndependent ? RuleMatcher.browserProfile($0) : nil }
            return [
                ClassificationRule(
                    matcher: .domain(domain),
                    andMatcher: profileMatter,
                    categoryID: content.categoryID,
                    scope: content.scope,
                    projectName: content.projectName,
                    organization: content.organization,
                    areaID: content.areaID,
                    activityType: content.activityType,
                    priority: profileMatter == nil ? defaultPriority : profileSpecificPriority,
                    origin: .learned,
                    createdAt: now
                ),
            ]
        }

        // (c) Other apps without a project hint: bundle ID → classification (never a project – an app serves many).
        // An explicitly chosen area ("Train") is learned even for apps with a built-in rule.
        guard !bundleID.isEmpty,
              content.isExplicitArea || !hasBuiltInAppRule(bundleID: bundleID, appName: features?.appName ?? segment.appName)
        else {
            return []
        }
        return [
            ClassificationRule(
                matcher: .bundleID(bundleID),
                categoryID: content.categoryID,
                scope: content.scope,
                organization: content.organization,
                areaID: content.areaID,
                activityType: content.activityType,
                priority: defaultPriority,
                origin: .learned,
                createdAt: now
            ),
        ]
    }

    /// The corrected classification for a one-click review verdict ("Work / Distraction / Break / Personal").
    /// Always `source .manual`, confidence 1, no review flag, with the matching `stateOverride`.
    public static func classification(for verdict: ReviewVerdict, base: Classification, settings: TrackerSettings) -> Classification {
        var result = base
        result.source = .manual
        result.confidence = 1
        result.needsReview = false
        // The stored area belongs to the old project/organization; storage derives it again from the new ones.
        result.areaID = nil

        switch verdict {
        case .work:
            let organization = base.organization ?? settings.defaultWorkOrganization
            result.scope = .work
            result.organization = organization
            result.projectName = base.projectName ?? settings.catchAllProjectName(for: organization)
            if RuleEngine.isAlwaysPersonal(base.categoryID) {
                result.categoryID = BuiltInCategory.research.id
                result.activityType = .research
            }
            result.stateOverride = .work
        case .distraction:
            if BuiltInCategory.definition(for: base.categoryID).productivity != .distracting {
                result.categoryID = BuiltInCategory.entertainment.id
            }
            result.scope = .personal
            result.projectName = nil
            result.organization = nil
            result.activityType = .other
            result.stateOverride = .distraction
        case .pause:
            // Learned like a distraction (the rule carries category and scope, never the override): later visits
            // become Distraction (> 60 s) or Break (> 5 min) – not "Personal", which the user did not choose.
            if BuiltInCategory.definition(for: base.categoryID).productivity != .distracting {
                result.categoryID = BuiltInCategory.entertainment.id
            }
            result.scope = .personal
            result.projectName = nil
            result.organization = nil
            result.activityType = .other
            result.stateOverride = .pause
        case .personal:
            result.categoryID = BuiltInCategory.personal.id
            result.scope = .personal
            result.projectName = nil
            result.organization = nil
            result.activityType = .other
            result.stateOverride = .personal
        }
        return result
    }

    /// The corrected classification for an explicit assignment in "Train" or "Belongs to…":
    /// area (and optionally project and activity) chosen by the user.
    ///
    /// Always `source .manual`, confidence 1, no review flag and no `stateOverride` – the area's "Counts as"
    /// decides the state, so a later change of the area applies retroactively. `project` should belong to `area`;
    /// for a click on the area alone pass its catch-all project ("Other") – storage files nil there, too.
    /// The topic is kept (storage never re-stores a nil topic).
    public static func classification(
        assigning area: Area,
        project: Project?,
        activity: ActivityType?,
        base: Classification,
        settings: TrackerSettings
    ) -> Classification {
        var result = base
        result.source = .manual
        result.confidence = 1
        result.needsReview = false
        result.stateOverride = nil
        result.areaID = area.id
        result.projectName = project?.name

        if area.kind == .work {
            result.scope = .work
            result.organization = area.name
            if RuleEngine.isAlwaysPersonal(base.categoryID) {
                // Otherwise the learned rule would carry "entertainment" and be forced personal again.
                result.categoryID = BuiltInCategory.research.id
                result.activityType = .research
            }
        } else {
            result.scope = .personal
            result.organization = nil
            if area.productivity == .distracting, BuiltInCategory.definition(for: base.categoryID).productivity != .distracting {
                result.categoryID = BuiltInCategory.entertainment.id
            }
        }

        if let activity {
            result.activityType = activity
        } else if area.productivity == .distracting, area.kind != .work {
            result.activityType = .consumption
        } else if !(area.kind == .work && RuleEngine.isAlwaysPersonal(base.categoryID)) {
            var implied = base.activityType == .other ? ActivityType.implied(byCategory: result.categoryID) : base.activityType
            if implied == .consumption { implied = .other }
            result.activityType = implied
        }
        return result
    }

    /// Whether assigning an area to this segment's context would become a rule (for the hint on a "Train"
    /// card). False for generic, research and distraction domains and browsers without a domain: those
    /// contexts are assigned retroactively only and stay open for the local AI.
    public static func learnsRule(fromAreaAssignmentOf segment: ActivitySegment) -> Bool {
        var corrected = segment.classification
        corrected.areaID = corrected.areaID ?? 1
        corrected.stateOverride = nil
        corrected.isPrivacyZone = false
        return !rules(from: segment, features: nil, corrected: corrected, now: Date(timeIntervalSince1970: 0)).isEmpty
    }

    /// True for domains no rule should be learned for (generic list, any google.*, built-in research and
    /// distraction domains).
    public static func isGenericDomain(_ domain: String) -> Bool {
        let domain = domain.lowercased()
        if genericDomains.contains(domain) || WebContext.isGoogleDomain(domain) { return true }
        let probe = ContextFeatures(bundleID: "", appName: "", isBrowser: true, host: domain, domain: domain)
        guard let hit = defaultIndex.match(probe) else { return false }
        return hit.isGeneric || hit.isAlwaysPersonal
    }

    // MARK: - Helpers

    /// What a learned rule may carry. Corrections with a non-work state override only set category/scope.
    private struct LearnedContent {
        var categoryID: String?
        var scope: Scope?
        var organization: String?
        var projectName: String?
        /// An area chosen explicitly (e.g. "Personal Hobbies"); nil = derived from project/organization.
        var areaID: Int64?
        var activityType: ActivityType?
        /// Distractions are distractions in every profile.
        var isProfileIndependent: Bool
        /// The user picked an area (and maybe a project) without a state override ("Train").
        var isExplicitArea = false

        init(_ corrected: Classification) {
            let category = corrected.categoryID.trimmingCharacters(in: .whitespacesAndNewlines)
            categoryID = category.isEmpty ? nil : category
            scope = corrected.scope == .unknown ? nil : corrected.scope
            isProfileIndependent = BuiltInCategory.definition(for: corrected.categoryID).productivity == .distracting
            if corrected.stateOverride != .pause {
                areaID = corrected.areaID // also private areas ("Personal Hobbies") and "Personal Media"
            }

            isExplicitArea = corrected.areaID != nil && corrected.stateOverride == nil
            // Projects of private areas ("Guitar" in "Personal Hobbies") are learned when the area was chosen.
            let carriesAssignment = (corrected.stateOverride == nil || corrected.stateOverride == .work)
                && (scope != .personal || isExplicitArea)
            guard carriesAssignment else { return }
            organization = scope == .personal ? nil : corrected.organization
            projectName = corrected.projectName
            activityType = RuleLearner.learnableActivities.contains(corrected.activityType) ? corrected.activityType : nil
        }
    }

    /// Hints from editors, terminals, Finder and document/design apps come from folder names.
    private static func learnsFromFolders(bundleID: String, category: String) -> Bool {
        if AppCatalog.isDeveloperTool(bundleID: bundleID) || AppCatalog.documentPathIsFolder(bundleID: bundleID) { return true }
        return RuleEngine.projectCategories.contains(category)
    }

    private static func sanitizedHint(_ hint: String) -> String? {
        let trimmed = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("@"), trimmed.count <= 100 else { return nil }
        return trimmed
    }

    private static func hasBuiltInAppRule(bundleID: String, appName: String) -> Bool {
        let probe = ContextFeatures(bundleID: bundleID, appName: appName)
        guard let hit = defaultIndex.match(probe) else { return false }
        switch hit.rule.matcher {
        case .bundleID, .appName: return true
        default: return false
        }
    }
}
