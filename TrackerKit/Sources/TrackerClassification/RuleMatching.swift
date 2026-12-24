import Foundation
import TrackerCore

extension RuleMatcher {
    /// True if the matcher matches the features. Case-insensitive; `.domain` also matches subdomains,
    /// `.browserProfile` and `.titleKeyword` are substring matches, `.accountEmail("@x.com")` matches the suffix.
    /// Empty matcher values never match.
    public func matches(_ features: ContextFeatures) -> Bool {
        switch self {
        case .bundleID(let bundleID):
            return Self.equal(features.bundleID, bundleID)
        case .appName(let name):
            return Self.equalFolded(features.appName, name)
        case .domain(let raw):
            guard let domain = Self.normalizedDomain(raw) else { return false }
            return [features.host, features.domain].contains { candidate in
                guard let candidate = candidate?.lowercased() else { return false }
                return candidate == domain || candidate.hasSuffix("." + domain)
            }
        case .host(let raw):
            guard let host = Self.normalizedDomain(raw), let featureHost = features.host?.lowercased() else { return false }
            return featureHost == host
        case .projectHint(let hint):
            guard let featureHint = features.projectHint else { return false }
            return Self.equalFolded(featureHint, hint)
        case .titleKeyword(let keyword):
            return Self.containsFolded(features.normalizedTitle, keyword)
        case .browserProfile(let profile):
            return Self.containsFolded(features.browserProfile, profile)
        case .accountEmail(let raw):
            let pattern = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !pattern.isEmpty, let email = features.accountEmail?.lowercased() else { return false }
            return pattern.hasPrefix("@") ? email.hasSuffix(pattern) : email == pattern
        }
    }

    private static func trimmed(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func equal(_ lhs: String, _ rhs: String) -> Bool {
        guard let rhs = trimmed(rhs) else { return false }
        return lhs.caseInsensitiveCompare(rhs) == .orderedSame
    }

    private static func equalFolded(_ lhs: String, _ rhs: String) -> Bool {
        guard let rhs = trimmed(rhs) else { return false }
        return lhs.trimmingCharacters(in: .whitespacesAndNewlines)
            .compare(rhs, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    private static func containsFolded(_ haystack: String?, _ needle: String) -> Bool {
        guard let haystack, let needle = trimmed(needle) else { return false }
        return haystack.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// "WWW.Example.com." → "example.com"; also accepts ".example.com".
    static func normalizedDomain(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasPrefix(".") { value.removeFirst() }
        return DomainParser.normalizeHost(value)
    }
}

extension ClassificationRule {
    /// True if `matcher` and (when set) `andMatcher` both match.
    public func matches(_ features: ContextFeatures) -> Bool {
        matcher.matches(features) && (andMatcher?.matches(features) ?? true)
    }

    /// Order of evaluation inside one origin: priority, then rules with a second condition, then age.
    static func evaluationOrder(_ lhs: ClassificationRule, _ rhs: ClassificationRule) -> Bool {
        if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
        if (lhs.andMatcher != nil) != (rhs.andMatcher != nil) { return lhs.andMatcher != nil }
        switch (lhs.id, rhs.id) {
        case let (l?, r?): return l < r
        case (.some, .none): return true
        case (.none, .some): return false
        case (.none, .none): return lhs.createdAt < rhs.createdAt
        }
    }
}
