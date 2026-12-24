import Foundation
import TrackerCore

/// Fast lookup of built-in rules by bundle ID, app name, host and domain.
struct BuiltInRuleIndex: Sendable {
    /// A built-in rule that matched, with what the engine needs to weigh it.
    struct Hit: Sendable {
        let rule: ClassificationRule
        let confidence: Double

        var categoryID: String? { rule.categoryID }
        /// Search engines / research domains: real classification is left to the LLM.
        var isGeneric: Bool { rule.categoryID == BuiltInCategory.research.id }
        /// Entertainment, social media and private apps: decided regardless of profile.
        var isAlwaysPersonal: Bool {
            guard let id = rule.categoryID else { return false }
            return BuiltInCategory.definition(for: id).productivity == .distracting || id == BuiltInCategory.personal.id
        }
    }

    private var byBundleID: [String: ClassificationRule] = [:]
    private var byAppName: [String: ClassificationRule] = [:]
    private var byHost: [String: ClassificationRule] = [:]
    private var byDomain: [String: ClassificationRule] = [:]
    /// Rules with other matchers or a second condition (checked linearly).
    private var others: [ClassificationRule] = []

    init(rules: [ClassificationRule]) {
        for rule in rules.sorted(by: ClassificationRule.evaluationOrder) {
            guard rule.andMatcher == nil else { others.append(rule); continue }
            switch rule.matcher {
            case .bundleID(let id): Self.insert(rule, key: id.lowercased(), into: &byBundleID)
            case .appName(let name): Self.insert(rule, key: name.lowercased(), into: &byAppName)
            case .host(let host): RuleMatcher.normalizedDomain(host).map { Self.insert(rule, key: $0, into: &byHost) }
            case .domain(let domain): RuleMatcher.normalizedDomain(domain).map { Self.insert(rule, key: $0, into: &byDomain) }
            default: others.append(rule)
            }
        }
    }

    private static func insert(_ rule: ClassificationRule, key: String, into table: inout [String: ClassificationRule]) {
        guard !key.isEmpty, table[key] == nil else { return }
        table[key] = rule
    }

    /// The best built-in rule for the features. Browsers are decided by the domain, other apps by the app
    /// (with the domain as fallback for web views).
    func match(_ features: ContextFeatures) -> Hit? {
        let app = appRule(features).map { Hit(rule: $0, confidence: RuleEngine.appRuleConfidence) }
        let web = webRule(features).map { Hit(rule: $0, confidence: RuleEngine.domainRuleConfidence) }
        let indexed = features.isBrowser ? (web ?? app) : (app ?? web)

        // `others` is sorted by priority, so the first match is the strongest one.
        if let rule = others.first(where: { $0.matches(features) }),
           rule.priority > (indexed?.rule.priority ?? Int.min) {
            return Hit(rule: rule, confidence: Self.confidence(of: rule.matcher))
        }
        return indexed
    }

    private func appRule(_ features: ContextFeatures) -> ClassificationRule? {
        byBundleID[features.bundleID.lowercased()] ?? byAppName[features.appName.lowercased()]
    }

    /// Exact host first, then the most specific matching domain suffix.
    private func webRule(_ features: ContextFeatures) -> ClassificationRule? {
        guard let host = (features.host ?? features.domain)?.lowercased() else { return nil }
        if let rule = byHost[host] { return rule }
        var candidate = Substring(host)
        while !candidate.isEmpty {
            if let rule = byDomain[String(candidate)] { return rule }
            guard let dot = candidate.firstIndex(of: ".") else { break }
            candidate = candidate[candidate.index(after: dot)...]
        }
        if let domain = features.domain?.lowercased() {
            if let rule = byDomain[domain] { return rule }
            // Country Google domains (google.fr, google.co.uk …) behave like google.com.
            if WebContext.isGoogleDomain(domain), host == domain { return byDomain["google.com"] }
        }
        return nil
    }

    private static func confidence(of matcher: RuleMatcher) -> Double {
        switch matcher {
        case .domain, .host: RuleEngine.domainRuleConfidence
        default: RuleEngine.appRuleConfidence
        }
    }
}
