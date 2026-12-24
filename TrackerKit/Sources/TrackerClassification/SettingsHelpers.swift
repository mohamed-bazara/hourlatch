import Foundation
import TrackerCore

extension TrackerSettings {
    /// Catch-all project of an organization: `fallbackProjectName` ("Other") for the default organization,
    /// otherwise the `defaultProject` of a work browser profile of that organization ("Products – General").
    public func catchAllProjectName(for organization: String?) -> String {
        guard let organization, organization.caseInsensitiveCompare(defaultWorkOrganization) != .orderedSame else {
            return fallbackProjectName
        }
        return workProfileDefaultProject(for: organization) ?? fallbackProjectName
    }

    /// `defaultProject` of the first work profile of the organization.
    func workProfileDefaultProject(for organization: String?) -> String? {
        guard let organization else { return nil }
        return browserProfiles.first {
            $0.scope == .work && $0.defaultProject != nil
                && $0.organization?.caseInsensitiveCompare(organization) == .orderedSame
        }?.defaultProject
    }

    /// Browser profile rule whose name is a case-insensitive substring of the detected profile.
    func profileRule(for profile: String?) -> BrowserProfileRule? {
        guard let profile, !profile.isEmpty else { return nil }
        return browserProfiles.first { rule in
            let name = rule.profileName.trimmingCharacters(in: .whitespacesAndNewlines)
            return !name.isEmpty && profile.range(of: name, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    /// Account rule for an e-mail address: exact address first, then "@domain" suffix.
    /// A pattern without "@" is treated as a domain.
    func accountRule(for email: String?) -> AccountRule? {
        guard let email = email?.lowercased(), !email.isEmpty else { return nil }
        let patterns = accountRules.map { rule -> (AccountRule, String) in
            var pattern = rule.emailPattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !pattern.isEmpty, !pattern.contains("@") { pattern = "@" + pattern }
            return (rule, pattern)
        }
        if let exact = patterns.first(where: { !$0.1.hasPrefix("@") && $0.1 == email }) { return exact.0 }
        return patterns.first(where: { $0.1.hasPrefix("@") && $0.1.count > 1 && email.hasSuffix($0.1) })?.0
    }
}
