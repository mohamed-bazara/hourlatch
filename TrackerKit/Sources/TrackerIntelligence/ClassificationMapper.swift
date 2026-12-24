import Foundation
import TrackerCore

/// The model's answer as a plain value (decoupled from the `@Generable` type, so it can be tested).
struct LLMAnswer: Sendable, Equatable {
    var categoryID: String
    /// Name from the request's areas, or empty.
    var areaName: String = ""
    var scope: Scope
    var isDistraction: Bool
    var projectName: String
    var activityType: ActivityType
    var topic: String
    /// 0 … 100
    var confidence: Int
}

/// Validates a model answer and turns it into a `Classification` (source `.llm`).
enum ClassificationMapper {
    /// Answers below this confidence (0 … 100) are marked for the evening review.
    static let reviewConfidenceThreshold = 70
    /// Confidence (0 … 100) when a fixed distraction rule (YouTube, Spotify) decided the result.
    static let certainRuleConfidence = 95
    /// Upper confidence bound for unclear work research filed under the catch-all project.
    static let unclearResearchMaxConfidence = 50

    static func classification(from answer: LLMAnswer, for request: LLMClassificationRequest) -> Classification {
        var categoryID = validCategoryID(answer.categoryID)
        var scope = answer.scope
        var isDistraction = answer.isDistraction || productivity(of: categoryID) == .distracting
        var confidence = min(max(answer.confidence, 0), 100)

        // The user's fixed rules win over the model (docs/09, section 3).
        switch UserRule.match(request) {
        case .alwaysDistraction:
            isDistraction = true
            categoryID = BuiltInCategory.entertainment.id
            confidence = max(confidence, certainRuleConfidence)
        case .alwaysWork:
            isDistraction = false
            scope = .work
            if productivity(of: categoryID) == .distracting || categoryID == BuiltInCategory.personal.id {
                categoryID = BuiltInCategory.coding.id
            }
        case nil:
            break
        }

        if isDistraction {
            if productivity(of: categoryID) != .distracting {
                categoryID = isSocialMedia(request) ? BuiltInCategory.social.id : BuiltInCategory.entertainment.id
            }
            scope = .personal
        }
        if categoryID == BuiltInCategory.personal.id {
            scope = .personal
        }

        var projectName: String?
        var organization: String?
        var projectAreaID: Int64?
        if scope == .work {
            let project = resolveProject(answer.projectName, in: request)
            if let project, isPrivateArea(project.areaID, in: request) {
                // A project in a private area ("Personal Hobbies") is private, whatever the model said.
                scope = .personal
                projectName = project.name
                projectAreaID = project.areaID
            } else {
                projectName = project?.name
                projectAreaID = project?.areaID
                organization = project?.organization ?? request.profileOrganization ?? request.defaultWorkOrganization
            }
        } else if !isDistraction, let project = resolveProject(answer.projectName, in: request),
                  project.areaID != nil, !same(project.name, request.fallbackProjectName) {
            // A private project (e.g. a hobby) – only if it belongs to an area.
            projectName = project.name
            projectAreaID = project.areaID
        }

        // Area: a known project's area wins, then the area of a work profile/account; else the named area if it exists; distractions fall back to
        // "Personal Media". YouTube and Spotify always stay there (docs/08, no. 9).
        let consumptionArea = consumptionArea(in: request)
        // The named area must fit the scope: a work area only for work, a private area only for private time.
        let namedArea = resolveArea(answer.areaName, in: request).flatMap { area in
            (area.kind == .work) == (scope == .work) ? area : nil
        }
        var areaID: Int64?
        if UserRule.match(request) == .alwaysDistraction {
            areaID = consumptionArea?.id
        } else if let projectAreaID {
            areaID = projectAreaID
        } else if scope == .work, let profileArea = request.profileOrganization.flatMap({ resolveArea($0, in: request) }) {
            areaID = profileArea.id // the work profile / account decides the organization, so also the area
        } else if let namedArea {
            areaID = namedArea.id
        } else if isDistraction {
            areaID = consumptionArea?.id
        }

        // Unclear work research without a real project (docs/09, section 3, step 7): always reviewed, low confidence.
        let isCatchAll = projectName.map { same($0, request.fallbackProjectName) } ?? true
        let isUnclearWorkResearch = scope == .work && categoryID == BuiltInCategory.research.id && isCatchAll
        if isUnclearWorkResearch {
            confidence = min(confidence, unclearResearchMaxConfidence)
        }
        let needsReview = isUnclearWorkResearch || confidence < reviewConfidenceThreshold

        return Classification(
            categoryID: categoryID,
            scope: scope,
            projectName: projectName,
            organization: organization,
            areaID: areaID,
            activityType: isDistraction ? .consumption : answer.activityType,
            confidence: Double(confidence) / 100,
            source: .llm,
            topic: TopicSanitizer.sanitize(answer.topic),
            needsReview: needsReview
        )
    }

    // MARK: - Validation

    /// A known category ID, otherwise "other".
    static func validCategoryID(_ raw: String) -> String {
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return BuiltInCategory.all.contains(where: { $0.id == id }) ? id : BuiltInCategory.other.id
    }

    /// The matching known project, the catch-all project, or nil (unknown names are dropped).
    static func resolveProject(_ raw: String, in request: LLMClassificationRequest) -> KnownProject? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'„“”")))
        guard !name.isEmpty else { return nil }
        if let known = request.knownProjects.first(where: { same($0.name, name) }) {
            return known
        }
        if same(name, request.fallbackProjectName) {
            return KnownProject(name: request.fallbackProjectName, organization: nil)
        }
        return nil
    }

    /// The matching active area, or nil (unknown names are dropped).
    static func resolveArea(_ raw: String, in request: LLMClassificationRequest) -> KnownArea? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'„“”")))
        guard !name.isEmpty else { return nil }
        return request.knownAreas.first { same($0.name, name) }
    }

    /// "Personal Media" by name, else – after a rename – the first private area that counts as distracting.
    static func consumptionArea(in request: LLMClassificationRequest) -> KnownArea? {
        resolveArea(Area.consumptionAreaName, in: request)
            ?? resolveArea(Area.legacyConsumptionAreaName, in: request)
            ?? request.knownAreas.first { $0.kind != .work && $0.productivity == .distracting }
    }

    /// The project's area is a known private area.
    private static func isPrivateArea(_ areaID: Int64?, in request: LLMClassificationRequest) -> Bool {
        guard let areaID, let area = request.knownAreas.first(where: { $0.id == areaID }) else { return false }
        return area.kind != .work
    }

    private static func same(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
    }

    private static func productivity(of categoryID: String) -> Productivity {
        BuiltInCategory.definition(for: categoryID).productivity
    }

    // MARK: - Hosts

    private static let socialMediaDomains = [
        "instagram.com", "facebook.com", "tiktok.com", "x.com", "twitter.com",
        "reddit.com", "threads.net", "pinterest.com", "snapchat.com", "bsky.app",
    ]

    static func isSocialMedia(_ request: LLMClassificationRequest) -> Bool {
        guard let host = request.domain?.lowercased() else { return false }
        return socialMediaDomains.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

/// The user's absolute rules that must hold whatever the model says (docs/09, section 3, step 3).
enum UserRule: Equatable {
    /// YouTube, Spotify in the foreground.
    case alwaysDistraction
    /// localhost, 127.0.0.1, *.local, *.test.
    case alwaysWork

    static func match(_ request: LLMClassificationRequest) -> UserRule? {
        let bundleID = request.bundleID.lowercased()
        if bundleID == "com.spotify.client" { return .alwaysDistraction }
        guard let host = request.domain?.lowercased() else { return nil }
        if host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be" || host == "open.spotify.com" {
            return .alwaysDistraction
        }
        if isLocalDevelopmentHost(host) { return .alwaysWork }
        return nil
    }

    /// `host` is a bare host name without port (as produced by `URLComponents.host`).
    static func isLocalDevelopmentHost(_ host: String) -> Bool {
        ["localhost", "127.0.0.1", "0.0.0.0", "::1", "[::1]"].contains(host)
            || host.hasSuffix(".localhost")
            || host.hasSuffix(".local")
            || host.hasSuffix(".test")
    }
}
