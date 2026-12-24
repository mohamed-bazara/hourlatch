import Foundation
import TrackerCore

/// A classification under construction. Every stage only fills fields that are still nil,
/// so an earlier (stronger) stage always wins.
struct ClassificationDraft {
    var categoryID: String?
    var scope: Scope?
    var projectName: String?
    var organization: String?
    var areaID: Int64?
    var activityType: ActivityType?
    var needsReview: Bool?

    mutating func fill(from rule: ClassificationRule) {
        fill(category: rule.categoryID)
        fill(scope: rule.scope)
        fill(project: rule.projectName)
        fill(organization: rule.organization)
        fill(area: rule.areaID)
        fill(activity: rule.activityType)
        if needsReview == nil { needsReview = rule.needsReview }
    }

    mutating func fill(category: String?) {
        if categoryID == nil { categoryID = Self.nonEmpty(category) }
    }

    mutating func fill(scope: Scope?) {
        if self.scope == nil { self.scope = scope }
    }

    mutating func fill(project: String?) {
        if projectName == nil { projectName = Self.nonEmpty(project) }
    }

    mutating func fill(organization: String?) {
        if self.organization == nil { self.organization = Self.nonEmpty(organization) }
    }

    mutating func fill(area: Int64?) {
        if areaID == nil { areaID = area }
    }

    /// A project matched by folder, keyword, domain or calendar (no rule named a project): its area and
    /// organization replace what app-wide rules ("Word → Products") set, its kind decides the scope.
    /// The only stage that overwrites: a project is more specific than an app or profile.
    mutating func assignProject(areaID: Int64?, organization: String?, isPrivate: Bool) {
        if let areaID { self.areaID = areaID }
        if isPrivate {
            self.organization = nil
        } else if let organization = Self.nonEmpty(organization) {
            self.organization = organization
        }
        scope = isPrivate ? .personal : .work
    }

    mutating func fill(activity: ActivityType?) {
        if activityType == nil { activityType = activity }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
