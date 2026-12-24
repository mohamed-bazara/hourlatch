import Foundation
import TrackerCore

/// Result of the rule-based classification.
public struct RuleResult: Sendable, Equatable {
    public var classification: Classification
    /// Database IDs of the user/learned rules that matched (for hit counters).
    public var matchedRuleIDs: [Int64]
    /// No personal rule decided the context: ask the local LLM once ("balanced", docs/11). Never for privacy
    /// zones, never when the LLM is disabled.
    public var shouldAskLLM: Bool

    public init(classification: Classification, matchedRuleIDs: [Int64], shouldAskLLM: Bool) {
        self.classification = classification
        self.matchedRuleIDs = matchedRuleIDs
        self.shouldAskLLM = shouldAskLLM
    }
}

/// The rule-based classifier (docs/09, section 3). Pure and synchronous; build it once per settings/rules change.
///
/// Pipeline – the first decisive stage wins, later stages only fill fields that are still empty:
/// a) privacy zone → b) user, then learned rules → c) context rules (localhost, distractions, browser profile /
/// account) → d) project from folder/title, domain or calendar event → e) built-in app/domain rules →
/// f) activity type defaults → g) fallback for unknown apps and generic browsing → h) area (project's area,
/// entertainment/social → "Personal Media") → i) LLM escalation "balanced": every context that no
/// *personal* rule decided (user/learned rule, project match, localhost with a project) is asked once.
public struct RuleEngine: Sendable {
    public static let ruleConfidence = 0.95
    public static let localhostConfidence = 0.9
    public static let projectConfidence = 0.9
    public static let contextRuleConfidence = 0.85
    public static let domainRuleConfidence = 0.85
    public static let appRuleConfidence = 0.8
    /// Project known from a folder/title, but the app or site is unknown.
    public static let projectWithoutCategoryConfidence = 0.5
    public static let fallbackConfidence = 0.4

    /// Categories where a project hint makes the classification certain.
    static let projectCategories: Set<String> = [BuiltInCategory.coding.id, BuiltInCategory.documents.id, BuiltInCategory.design.id]
    /// Services that become "Personal" (not work, not distraction) in a private profile.
    static let quietPersonalCategories: Set<String> = [
        BuiltInCategory.communication.id, BuiltInCategory.planning.id, BuiltInCategory.documents.id,
    ]
    /// Productive categories that may still be work in a private profile while a code project is active.
    static let codingCategories: Set<String> = [BuiltInCategory.coding.id, BuiltInCategory.ai.id]

    private let settings: TrackerSettings
    private let userRules: [ClassificationRule]
    private let learnedRules: [ClassificationRule]
    private let builtIns: BuiltInRuleIndex
    private let projects: KnownProjectMatcher
    /// Active area receiving entertainment and social media ("Personal Media"), if it exists.
    private let consumptionAreaID: Int64?
    /// IDs of private areas (kind not `.work`): their projects are private, not work.
    private let privateAreaIDs: Set<Int64>
    /// IDs of archived areas: no new time goes there ("Unassigned" instead).
    private let archivedAreaIDs: Set<Int64>

    /// - Parameters:
    ///   - rules: user and learned rules from the database. Built-in rules passed here replace
    ///     `BuiltInRules.all`; if none are passed, the defaults are used.
    ///   - projects: known projects (names/keywords/folders, domains and calendar keywords map to a project,
    ///     its area and organization).
    ///   - areas: the user's areas (used to file entertainment and social media under "Personal Media").
    ///   - now: creation date for the default built-in rules.
    public init(
        settings: TrackerSettings,
        rules: [ClassificationRule],
        projects: [Project],
        areas: [Area] = [],
        now: Date = Date()
    ) {
        self.settings = settings
        self.userRules = rules.filter { $0.origin == .user }.sorted(by: ClassificationRule.evaluationOrder)
        self.learnedRules = rules.filter { $0.origin == .learned }.sorted(by: ClassificationRule.evaluationOrder)
        let storedBuiltIns = rules.filter { $0.origin == .builtIn }
        self.builtIns = BuiltInRuleIndex(rules: storedBuiltIns.isEmpty ? BuiltInRules.all(createdAt: now) : storedBuiltIns)
        self.projects = KnownProjectMatcher(projects: projects)
        self.consumptionAreaID = Self.consumptionArea(in: areas)?.id
        self.privateAreaIDs = Set(areas.filter { $0.kind != .work }.compactMap(\.id))
        self.archivedAreaIDs = Set(areas.filter(\.isArchived).compactMap(\.id))
    }

    /// The area unless it is archived.
    private func activeArea(_ areaID: Int64?) -> Int64? {
        guard let areaID, !archivedAreaIDs.contains(areaID) else { return nil }
        return areaID
    }

    private func isPrivateArea(_ areaID: Int64?) -> Bool {
        areaID.map(privateAreaIDs.contains) ?? false
    }

    /// The active area for entertainment and social media: "Personal Media" by name, else – after a rename –
    /// the first active private area that counts as distracting.
    public static func consumptionArea(in areas: [Area]) -> Area? {
        let active = areas.filter { !$0.isArchived }
        func named(_ name: String) -> Area? {
            active.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }
        return named(Area.consumptionAreaName) ?? named(Area.legacyConsumptionAreaName)
            ?? active.sorted { $0.sortOrder < $1.sortOrder }.first { $0.kind != .work && $0.productivity == .distracting }
    }

    /// Classifies one screen context.
    /// - Parameters:
    ///   - features: from `FeatureExtractor`.
    ///   - window: the raw window, if still available (used for the privacy-zone check only).
    ///   - recent: recent code project etc., maintained by the app.
    public func classify(_ features: ContextFeatures, window: WindowSnapshot?, recent: RecentContext) -> RuleResult {
        // a) Privacy zone: fixed result, no details, no LLM.
        if let zone = privacyZoneKind(features, window: window) {
            return RuleResult(classification: zone.classification, matchedRuleIDs: [], shouldAskLLM: false)
        }

        var draft = ClassificationDraft()
        var decision: Decision?
        let recentProject = recent.codeProject(within: settings.localhostAttributionWindow)
        let builtIn = builtIns.match(features)
        let context = browsingContext(for: features)

        // b) User rules, then learned rules.
        let matchedRules = matchingRules(for: features)
        matchedRules.forEach { draft.fill(from: $0) }
        if !matchedRules.isEmpty {
            let source: ClassificationSource = matchedRules.contains { $0.origin == .user } ? .userRule : .learnedRule
            decision = Decision(source: source, confidence: Self.ruleConfidence, isPersonal: true)
        }

        // c) Localhost = work on the current code project, in every browser profile.
        if features.isLocalhost {
            let project = recentProject.map { resolvedProject(forHint: $0.name) }
            let contextOrganization = context?.scope == .work ? context?.organization : nil
            draft.fill(category: BuiltInCategory.coding.id)
            draft.fill(scope: .work)
            draft.fill(project: project?.name)
            draft.fill(area: project?.areaID)
            draft.fill(organization: project?.organization ?? contextOrganization ?? settings.defaultWorkOrganization)
            draft.fill(activity: .implementation)
            // Localhost with a known code project is decided by the project; without one the AI may still help.
            decision = decision ?? Decision(source: .contextRule, confidence: Self.localhostConfidence, isPersonal: project != nil)
        }

        // c) Entertainment, social media and private apps win over any profile (YouTube is always a distraction).
        if draft.categoryID == nil, let hit = builtIn, hit.isAlwaysPersonal {
            draft.fill(from: hit.rule)
            draft.fill(scope: .personal)
            decision = decision ?? Decision(source: .builtInRule, confidence: hit.confidence, isPersonal: false)
        }

        let knownCategory = draft.categoryID ?? builtIn.flatMap { $0.isGeneric ? nil : $0.categoryID }
        let alwaysPersonal = knownCategory.map(Self.isAlwaysPersonal) ?? false

        // c) Browser profile / Google account → scope and organization.
        let effect = (features.isLocalhost || alwaysPersonal)
            ? nil
            : contextEffect(context, category: knownCategory, codeProjectActive: recentProject != nil)

        // d) Project from folder, repository or known project names.
        // A project in a private area ("Personal Hobbies") is private, also in a private browser profile.
        // A folder/domain rule that chose another area (e.g. "Area only" in Train) beats the project.
        let pinnedArea = Self.contextSpecificArea(of: matchedRules)
        func pinnedElsewhere(_ projectArea: Int64?) -> Bool {
            // A project without area (an unconfigured folder) does not conflict with the rule's area.
            guard let pinnedArea, let projectArea else { return false }
            return projectArea != pinnedArea
        }
        var projectApplied = false
        if let hint = features.projectHint, draft.projectName == nil, !alwaysPersonal, draft.scope != .personal {
            let project = resolvedProject(forHint: hint)
            let isPrivate = isPrivateArea(project.areaID)
            if !pinnedElsewhere(project.areaID), isPrivate || !(effect?.scope == .personal && features.isBrowser) {
                draft.fill(project: project.name)
                // A known project's area and organization beat the profile and app-wide rules without project.
                draft.assignProject(areaID: project.areaID, organization: project.organization, isPrivate: isPrivate)
                projectApplied = true
            }
        }

        // d) Project from its domains, or – in a meeting – from the calendar event's keywords.
        if draft.projectName == nil, !alwaysPersonal, draft.scope != .personal {
            let isMeeting = knownCategory == BuiltInCategory.meetings.id
            // The URL path only matters for project domains with a path; it is not kept.
            let path = features.host == nil ? nil : window?.url.flatMap { URLComponents(string: $0)?.path }
            let match = projects.project(forHost: features.host ?? features.domain, path: path)
                ?? (isMeeting ? projects.project(forCalendarTitle: recent.calendarEventTitle) : nil)
            if let match, !pinnedElsewhere(match.areaID) {
                draft.fill(project: match.name)
                draft.assignProject(areaID: match.areaID, organization: match.organization, isPrivate: isPrivateArea(match.areaID))
                projectApplied = true
            }
        }

        if let effect {
            draft.fill(scope: effect.scope)
            // A private project in a work profile stays private: no work organization.
            if draft.scope == .work { draft.fill(organization: effect.organization) }
            if draft.scope == .personal, let knownCategory, Self.quietPersonalCategories.contains(knownCategory) {
                draft.fill(activity: .other)
            }
        }
        if projectApplied, draft.scope == .work { draft.fill(organization: settings.defaultWorkOrganization) }

        // e) Built-in app/domain rule (generic browsing is left to the fallback).
        let builtInDecides = builtIn.map { !$0.isGeneric } ?? false
        if builtInDecides, let hit = builtIn { draft.fill(from: hit.rule) }

        // Work profiles: real work without a project goes to the profile's collective project.
        if let effect, effect.scope == .work, draft.scope == .work, draft.categoryID != nil, !features.isLocalhost {
            draft.fill(project: effect.defaultProject)
        }

        if decision == nil {
            if builtInDecides, let hit = builtIn {
                if projectApplied {
                    let strong = draft.categoryID.map(Self.projectCategories.contains) ?? false
                    decision = Decision(source: .projectRule, confidence: strong ? Self.projectConfidence : hit.confidence,
                                        isPersonal: true)
                } else if effect != nil {
                    decision = Decision(source: .contextRule, confidence: max(hit.confidence, Self.contextRuleConfidence),
                                        isPersonal: false)
                } else {
                    decision = Decision(source: .builtInRule, confidence: hit.confidence, isPersonal: false)
                }
            } else if projectApplied {
                draft.fill(category: BuiltInCategory.research.id)
                decision = Decision(source: .projectRule, confidence: Self.projectWithoutCategoryConfidence, isPersonal: true)
            }
        }

        // g) Fallback for unknown apps and generic browsing (search engines, research and unknown domains).
        let isFallback = decision == nil
        if isFallback { applyFallback(to: &draft) }
        let outcome = decision ?? Decision(source: .fallback, confidence: Self.fallbackConfidence, isPersonal: false)

        // Rules may leave the category open.
        draft.fill(category: builtIn?.categoryID ?? BuiltInCategory.other.id)
        let categoryID = draft.categoryID ?? BuiltInCategory.other.id
        draft.fill(scope: Self.defaultScope(for: categoryID))
        if draft.scope == .work { draft.fill(organization: settings.defaultWorkOrganization) }

        // f) Activity type defaults.
        draft.fill(activity: Self.defaultActivity(for: categoryID, hasProject: draft.projectName != nil))

        // h) Area: a rule's area, else the project's area (storage also derives it from the organization),
        // else entertainment and social media go to "Personal Media".
        // "Other" exists in every area: with another organization storage picks the one of that area.
        if let project = draft.projectName.flatMap({ projects.project(forHint: $0) }),
           !project.isCatchAll || draft.organization == nil || draft.organization == project.organization {
            draft.fill(area: project.areaID)
        }
        if draft.areaID == nil, draft.projectName == nil, Self.isConsumption(categoryID) {
            draft.fill(area: consumptionAreaID)
        }

        let classification = Classification(
            categoryID: categoryID,
            scope: draft.scope ?? .unknown,
            projectName: draft.projectName,
            organization: draft.organization,
            areaID: activeArea(draft.areaID),
            activityType: draft.activityType ?? .other,
            confidence: outcome.confidence,
            source: outcome.source,
            needsReview: isFallback || (draft.needsReview ?? false)
        )

        // i) LLM escalation "balanced": built-in, profile and fallback results are only hints.
        let askLLM = settings.llmEnabled && !outcome.isPersonal
        return RuleResult(
            classification: classification,
            matchedRuleIDs: matchedRules.compactMap(\.id),
            shouldAskLLM: askLLM
        )
    }

    /// Combines an LLM answer with the rule result of the same context (docs/09, section 3: the project
    /// from folders, step 4, comes before the LLM, step 6).
    ///
    /// When the rules derived the project from a folder, repository or project name (`.projectRule` with a
    /// project hint), the LLM only contributes category, activity type, confidence and topic; project,
    /// organization, work scope and the review flag of the rules stay (the review asks "work or not?", which
    /// the folder already answers). An answer that contradicts the work project (distraction or private)
    /// keeps the rules' category and is marked for review.
    ///
    /// A work browser profile or work account (`.contextRule` with scope work) is the user's own setting: the
    /// answer cannot make it private, and without a real project of its own the rules' organization and
    /// collective project ("Products – General") stay. In meetings (window titles like "Zoom Meeting" are the
    /// same for every call) the answer's project is not used.
    /// Otherwise the answer is returned (a distraction without area goes to the private consumption area).
    ///
    /// The answer may come from the 24 h cache: a project it names is mapped to the project as it is *now*
    /// (renamed projects keep their old name as folder hint; moved projects bring their current area).
    /// Archived areas never receive new time.
    public func merging(llmAnswer answer: Classification, into rules: Classification, features: ContextFeatures) -> Classification {
        var merged = mergingCurrent(llmAnswer: canonicalized(answer), into: rules, features: features)
        merged.areaID = activeArea(merged.areaID)
        return merged
    }

    /// The answer with its project's current name, area and organization (unknown names and the shared catch-all
    /// project stay as they are – the catch-all collects time of several areas).
    func canonicalized(_ answer: Classification) -> Classification {
        guard let name = answer.projectName,
              name.caseInsensitiveCompare(settings.fallbackProjectName) != .orderedSame,
              let project = projects.project(forHint: name)
        else { return answer }
        var result = answer
        result.projectName = project.name
        result.areaID = project.areaID
        if isPrivateArea(project.areaID) {
            result.scope = .personal
            result.organization = nil
        } else if result.scope == .work, let organization = project.organization {
            result.organization = organization
        }
        return result
    }

    private func mergingCurrent(llmAnswer answer: Classification, into rules: Classification, features: ContextFeatures) -> Classification {
        guard !rules.isPrivacyZone else { return answer }
        if rules.source == .contextRule, rules.scope == .work {
            return mergingIntoWorkContext(answer, rules: rules)
        }
        guard rules.source == .projectRule, features.projectHint != nil, let project = rules.projectName else {
            var kept = answer
            if rules.categoryID == BuiltInCategory.meetings.id, rules.projectName == nil, answer.projectName != nil {
                kept.projectName = nil
                if !isPrivateArea(answer.areaID) { kept.areaID = nil }
            }
            // Without an area from the AI, a distraction goes to the private consumption area – never to a work
            // area the rules picked (e.g. the catch-all project of a work profile).
            if kept.areaID == nil, kept.productivity == .distracting {
                kept.areaID = isPrivateArea(rules.areaID) ? rules.areaID : consumptionAreaID
            }
            return kept
        }
        var merged = answer
        merged.projectName = project
        merged.organization = rules.organization ?? settings.defaultWorkOrganization
        merged.areaID = rules.areaID
        merged.scope = .work
        merged.stateOverride = nil
        merged.needsReview = rules.needsReview
        if Self.isAlwaysPersonal(answer.categoryID) || answer.scope == .personal {
            merged.categoryID = rules.categoryID
            merged.activityType = rules.activityType
            merged.needsReview = true
        }
        return merged
    }

    /// A work profile/account context: scope work and the rules' organization stay; the answer contributes
    /// category, activity, confidence, topic and – if it names a real work project – the project.
    private func mergingIntoWorkContext(_ answer: Classification, rules: Classification) -> Classification {
        var merged = answer
        merged.scope = .work
        merged.stateOverride = nil
        let catchAll = settings.catchAllProjectName(for: rules.organization)
        let answerProject = answer.projectName.flatMap { name -> String? in
            let isCatchAll = name.caseInsensitiveCompare(catchAll) == .orderedSame
                || name.caseInsensitiveCompare(settings.fallbackProjectName) == .orderedSame
            return isCatchAll || answer.scope != .work || isPrivateArea(answer.areaID) ? nil : name
        }
        if let answerProject, rules.categoryID != BuiltInCategory.meetings.id {
            merged.projectName = answerProject
            merged.organization = answer.organization ?? rules.organization
        } else {
            merged.projectName = rules.projectName
            merged.organization = rules.organization
            merged.areaID = rules.areaID
        }
        if merged.areaID.map(privateAreaIDs.contains) == true { merged.areaID = rules.areaID }
        if Self.isAlwaysPersonal(answer.categoryID) || answer.scope == .personal {
            merged.categoryID = rules.categoryID
            merged.activityType = rules.activityType
            merged.needsReview = true
        }
        return merged
    }

    /// Short review topic for the 24 h `SegmentDetail` ("Search: solar storage" or the page title).
    /// Detail data – never store it long-term.
    public static func suggestedTopic(for features: ContextFeatures) -> String? {
        if let query = features.searchQuery { return String("Search: \(query)".prefix(120)) }
        return features.normalizedTitle.map { String($0.prefix(120)) }
    }

    // MARK: - Stages

    private struct Decision {
        let source: ClassificationSource
        let confidence: Double
        /// Decided by the user's own rules or projects – the local AI is not asked.
        let isPersonal: Bool
    }

    /// Scope/organization from a browser profile or Google account.
    private struct BrowsingContext {
        let scope: Scope
        let organization: String?
        let defaultProject: String?
    }

    private func privacyZoneKind(_ features: ContextFeatures, window: WindowSnapshot?) -> PrivacyZoneKind? {
        let zones = settings.privacyZones
        let inZone = (window.map(zones.isPrivacyZone) ?? false)
            || zones.containsApp(bundleID: features.bundleID, appName: features.appName)
            || zones.containsHost(features.host)
            || zones.containsHost(features.domain)
        guard inZone else { return nil }
        let host = features.host ?? window.flatMap { PrivacyZones.host(of: $0.url) } ?? features.domain
        return PrivacyZoneKind(bundleID: features.bundleID, appName: features.appName, host: host)
    }

    /// The area set by the matched rules, if the rule that set it is specific to this context (folder, domain,
    /// host or title keyword) rather than app-, profile- or account-wide. Such a rule is as specific as a
    /// project match, so it is not overruled by one (`fill(from:)` keeps the first rule's area).
    static func contextSpecificArea(of rules: [ClassificationRule]) -> Int64? {
        guard let rule = rules.first(where: { $0.areaID != nil }) else { return nil }
        let isSpecific = [rule.matcher, rule.andMatcher].compactMap { $0 }.contains { matcher in
            switch matcher {
            case .domain, .host, .projectHint, .titleKeyword: true
            default: false
            }
        }
        return isSpecific ? rule.areaID : nil
    }

    private func matchingRules(for features: ContextFeatures) -> [ClassificationRule] {
        userRules.filter { $0.matches(features) } + learnedRules.filter { $0.matches(features) }
    }

    /// The account decides for Google services, otherwise the browser profile (account as fallback).
    private func browsingContext(for features: ContextFeatures) -> BrowsingContext? {
        let account = settings.accountRule(for: features.accountEmail).map {
            BrowsingContext(
                scope: $0.scope,
                organization: $0.organization,
                defaultProject: $0.scope == .work ? settings.workProfileDefaultProject(for: $0.organization) : nil
            )
        }
        let profile = settings.profileRule(for: features.browserProfile).map {
            BrowsingContext(scope: $0.scope, organization: $0.organization, defaultProject: $0.defaultProject)
        }
        if WebContext.isGoogleDomain(features.domain), let account { return account }
        return profile ?? account
    }

    /// What the profile/account contributes. A private profile does not hide work: coding/AI sites and
    /// unclear browsing count as work while a code project was used recently (docs/08, answer 12).
    private func contextEffect(_ context: BrowsingContext?, category: String?, codeProjectActive: Bool) -> BrowsingContext? {
        guard let context else { return nil }
        switch context.scope {
        case .work:
            return context
        case .personal:
            let mayBeWork = category == nil || category.map(Self.codingCategories.contains) == true
            if codeProjectActive && mayBeWork { return nil }
            return BrowsingContext(scope: .personal, organization: nil, defaultProject: nil)
        case .unknown:
            return nil
        }
    }

    /// Unclear context: private profile → private research; otherwise work → organization → catch-all project.
    private func applyFallback(to draft: inout ClassificationDraft) {
        draft.fill(category: BuiltInCategory.research.id)
        draft.needsReview = true
        guard draft.scope != .personal else { return }
        draft.fill(scope: .work)
        draft.fill(organization: settings.defaultWorkOrganization)
        draft.fill(project: settings.catchAllProjectName(for: draft.organization))
    }

    /// Canonical project name, organization and area for a folder hint.
    private func resolvedProject(forHint hint: String) -> (name: String, organization: String?, areaID: Int64?) {
        if let project = projects.project(forHint: hint) { return (project.name, project.organization, project.areaID) }
        return (hint, nil, nil)
    }

    // MARK: - Defaults

    static func isAlwaysPersonal(_ categoryID: String) -> Bool {
        categoryID == BuiltInCategory.personal.id
            || BuiltInCategory.definition(for: categoryID).productivity == .distracting
    }

    /// Entertainment and social media ("Consumption").
    static func isConsumption(_ categoryID: String) -> Bool {
        categoryID == BuiltInCategory.entertainment.id || categoryID == BuiltInCategory.social.id
    }

    static func defaultScope(for categoryID: String) -> Scope {
        if isAlwaysPersonal(categoryID) { return .personal }
        return BuiltInCategory.definition(for: categoryID).productivity == .productive ? .work : .unknown
    }

    /// Activity type defaults (docs/09, step f).
    static func defaultActivity(for categoryID: String, hasProject: Bool) -> ActivityType {
        switch categoryID {
        case BuiltInCategory.coding.id, BuiltInCategory.design.id: .implementation
        case BuiltInCategory.meetings.id: .meeting
        case BuiltInCategory.communication.id: .communication
        case BuiltInCategory.planning.id: .planning
        case BuiltInCategory.documents.id: hasProject ? .implementation : .other
        case BuiltInCategory.ai.id: hasProject ? .implementation : .research
        case BuiltInCategory.research.id: .research
        case BuiltInCategory.finance.id, BuiltInCategory.system.id: .admin
        case BuiltInCategory.entertainment.id, BuiltInCategory.social.id: .consumption
        default: .other
        }
    }
}
