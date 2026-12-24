import Foundation
import TrackerCore

// MARK: - User and learned classification rules

extension TrackerDatabase {
    /// All stored rules (user + learned; built-in rules live in code), highest priority first.
    /// Rows whose matcher cannot be decoded (e.g. written by a newer version) are skipped.
    public func rules() throws -> [ClassificationRule] {
        try sync { connection in
            try connection.query(RuleSQL.all, [], Self.makeRule)
        }
    }

    /// Stores a user or learned rule and returns its id (`rule.id` is ignored).
    /// Built-in rules are refused (`invalidArgument`): they are defined in code.
    @discardableResult
    public func insertRule(_ rule: ClassificationRule) throws -> Int64 {
        guard rule.origin != .builtIn else {
            throw TrackerDatabaseError.invalidArgument("built-in rules are not stored")
        }
        let bindings = try Self.ruleBindings(rule)
        return try sync { connection in
            try connection.run(RuleSQL.insert, bindings)
            return connection.lastInsertRowID
        }
    }

    /// Saves all fields of an existing rule (`rule.id` required).
    public func updateRule(_ rule: ClassificationRule) throws {
        guard let id = rule.id else { throw TrackerDatabaseError.invalidArgument("rule has no id") }
        guard rule.origin != .builtIn else {
            throw TrackerDatabaseError.invalidArgument("built-in rules are not stored")
        }
        let bindings = try Self.ruleBindings(rule) + [id]
        try sync { connection in
            guard try connection.run(RuleSQL.update, bindings) == 1 else {
                throw TrackerDatabaseError.notFound("rule")
            }
        }
    }

    /// Stores a learned rule without creating duplicates: if a learned rule with the same condition
    /// (`matcher` + `andMatcher`, compared case-insensitively) exists, its target fields, priority and
    /// creation date are replaced while it keeps its id and hit count. Otherwise the rule is inserted.
    /// Returns the id of the stored rule. Only `.learned` rules are accepted (`invalidArgument` otherwise).
    @discardableResult
    public func upsertLearnedRule(_ rule: ClassificationRule) throws -> Int64 {
        guard rule.origin == .learned else {
            throw TrackerDatabaseError.invalidArgument("only learned rules can be upserted")
        }
        let condition = RuleCondition(rule)
        return try sync { connection in
            try connection.transaction {
                let existing = try connection.query(RuleSQL.all, [], Self.makeRule)
                    .first { $0.origin == .learned && RuleCondition($0) == condition }
                if let existing, let id = existing.id {
                    var merged = rule
                    merged.id = id
                    merged.hitCount = existing.hitCount
                    try connection.run(RuleSQL.update, try Self.ruleBindings(merged) + [id])
                    return id
                }
                try connection.run(RuleSQL.insert, try Self.ruleBindings(rule))
                return connection.lastInsertRowID
            }
        }
    }

    /// Deletes a rule; unknown ids are ignored.
    public func deleteRule(id: Int64) throws {
        try sync { connection in
            _ = try connection.run(RuleSQL.delete, [id])
        }
    }

    /// Adds one hit per occurrence of an id (unknown ids are ignored).
    public func incrementRuleHits(ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        try sync { connection in
            try connection.transaction {
                for id in ids {
                    try connection.run(RuleSQL.incrementHits, [id])
                }
            }
        }
    }

    // MARK: - Internal

    /// Bindings in the column order of `RuleSQL.insert` / `RuleSQL.update`.
    static func ruleBindings(_ rule: ClassificationRule) throws -> [any SQLBindable] {
        let matcher = try JSONColumn.encode(rule.matcher)
        let andMatcher = try rule.andMatcher.map { try JSONColumn.encode($0) }
        return [
            matcher, andMatcher, rule.categoryID, rule.scope?.rawValue, rule.projectName, rule.organization,
            rule.activityType?.rawValue, rule.needsReview, rule.priority, rule.origin.rawValue, rule.hitCount,
            rule.createdAt, rule.areaID,
        ]
    }

    static func makeRule(_ row: SQLiteRow) -> ClassificationRule? {
        guard let matcher = JSONColumn.decode(RuleMatcher.self, from: row.string(1)) else { return nil }
        let andMatcher: RuleMatcher?
        if row.isNull(2) {
            andMatcher = nil
        } else {
            // A second condition that cannot be decoded must not silently widen the rule.
            guard let decoded = JSONColumn.decode(RuleMatcher.self, from: row.string(2)) else { return nil }
            andMatcher = decoded
        }
        var rule = ClassificationRule(
            id: row.int64(0),
            matcher: matcher,
            andMatcher: andMatcher,
            categoryID: row.string(3),
            scope: row.string(4).flatMap(Scope.init(rawValue:)),
            projectName: row.string(5),
            organization: row.string(6),
            activityType: row.string(7).flatMap(ActivityType.init(rawValue:)),
            needsReview: row.isNull(8) ? nil : row.bool(8),
            priority: row.int(9),
            origin: row.string(10).flatMap(RuleOrigin.init(rawValue:)) ?? .user,
            hitCount: row.int(11),
            createdAt: row.date(12)
        )
        rule.areaID = row.isNull(13) ? nil : row.int64(13)
        return rule
    }
}

/// The condition part of a rule, case-insensitive, used to find duplicates of learned rules.
struct RuleCondition: Equatable {
    let matcher: String
    let andMatcher: String?

    init(_ rule: ClassificationRule) {
        matcher = Self.key(rule.matcher)
        andMatcher = rule.andMatcher.map(Self.key)
    }

    static func key(_ matcher: RuleMatcher) -> String {
        let (kind, value): (String, String)
        switch matcher {
        case .bundleID(let v): (kind, value) = ("bundleID", v)
        case .appName(let v): (kind, value) = ("appName", v)
        case .domain(let v): (kind, value) = ("domain", v)
        case .host(let v): (kind, value) = ("host", v)
        case .projectHint(let v): (kind, value) = ("projectHint", v)
        case .titleKeyword(let v): (kind, value) = ("titleKeyword", v)
        case .browserProfile(let v): (kind, value) = ("browserProfile", v)
        case .accountEmail(let v): (kind, value) = ("accountEmail", v)
        }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
            .lowercased()
        return kind + ":" + normalized
    }
}

enum RuleSQL {
    static let all = """
        SELECT id, matcher, and_matcher, category_id, scope, project_name, organization, activity_type,
               needs_review, priority, origin, hit_count, created_at, area_id
        FROM rules
        WHERE origin <> 'builtIn'
        ORDER BY priority DESC, id
        """
    static let insert = """
        INSERT INTO rules (matcher, and_matcher, category_id, scope, project_name, organization, activity_type,
                           needs_review, priority, origin, hit_count, created_at, area_id)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """
    static let update = """
        UPDATE rules
        SET matcher = ?, and_matcher = ?, category_id = ?, scope = ?, project_name = ?, organization = ?,
            activity_type = ?, needs_review = ?, priority = ?, origin = ?, hit_count = ?, created_at = ?,
            area_id = ?
        WHERE id = ?
        """
    static let delete = "DELETE FROM rules WHERE id = ?"
    static let incrementHits = "UPDATE rules SET hit_count = hit_count + 1 WHERE id = ?"
}
