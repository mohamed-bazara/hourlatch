import Foundation
import TrackerCore

/// v2: areas ("Areas"), projects with area and detection hints, segments with area and permanent topic,
/// rules with area (docs/11-areas.md).
///
/// Additive only. Every step checks what already exists, so running it again changes nothing. Old columns
/// (`organization`, `category_id`) stay readable. Runs inside the migration transaction.
enum SchemaV2 {
    static func migrate(_ connection: SQLiteConnection) throws {
        try connection.execute(createAreas)
        try addColumns(connection)
        try connection.execute("""
            CREATE INDEX IF NOT EXISTS segments_area ON segments(area_id);
            CREATE INDEX IF NOT EXISTS projects_area ON projects(area_id);
            """)
        try seedDefaultAreas(connection, now: Date())
        try backfill(connection, now: Date())
    }

    static let createAreas = """
        CREATE TABLE IF NOT EXISTS areas (
            id           INTEGER PRIMARY KEY,
            name         TEXT    NOT NULL UNIQUE COLLATE NOCASE,
            color        TEXT    NOT NULL,
            symbol       TEXT    NOT NULL,
            kind         TEXT    NOT NULL,
            productivity TEXT    NOT NULL,
            sort_order   INTEGER NOT NULL DEFAULT 0,
            archived     INTEGER NOT NULL DEFAULT 0,
            created_at   REAL    NOT NULL
        );
        """

    /// (table, column, definition)
    static let newColumns: [(String, String, String)] = [
        ("projects", "area_id", "INTEGER REFERENCES areas(id) ON DELETE SET NULL"),
        ("projects", "color", "TEXT"),
        ("projects", "folders", "TEXT NOT NULL DEFAULT '[]'"),
        ("projects", "domains", "TEXT NOT NULL DEFAULT '[]'"),
        ("projects", "calendar_keywords", "TEXT NOT NULL DEFAULT '[]'"),
        ("projects", "notes", "TEXT"),
        ("segments", "area_id", "INTEGER REFERENCES areas(id) ON DELETE SET NULL"),
        ("segments", "topic", "TEXT"),
        ("rules", "area_id", "INTEGER REFERENCES areas(id) ON DELETE SET NULL"),
    ]

    static func addColumns(_ connection: SQLiteConnection) throws {
        for (table, column, definition) in newColumns where try !hasColumn(connection, table: table, column: column) {
            try connection.execute("ALTER TABLE \(table) ADD COLUMN \(column) \(definition)")
        }
    }

    static func hasColumn(_ connection: SQLiteConnection, table: String, column: String) throws -> Bool {
        try connection.query("PRAGMA table_info(\(table))", [], { $0.string(1) }).contains(column)
    }

    /// Inserts the default areas if there are none yet.
    static func seedDefaultAreas(_ connection: SQLiteConnection, now: Date) throws {
        let count = try connection.queryFirst("SELECT COUNT(*) FROM areas") { $0.int(0) } ?? 0
        guard count == 0 else { return }
        for area in Area.defaults(createdAt: now) {
            try insertArea(connection, area)
        }
    }

    @discardableResult
    static func insertArea(_ connection: SQLiteConnection, _ area: Area) throws -> Int64 {
        try connection.run(AreaSQL.insert, [
            area.name, area.colorHex, area.symbol, area.kind.rawValue, area.productivity.rawValue,
            area.sortOrder, area.isArchived, area.createdAt,
        ], cache: false)
        return connection.lastInsertRowID
    }

    // MARK: - Backfill

    static func backfill(_ connection: SQLiteConnection, now: Date) throws {
        var areas = try AreaLookup(connection)

        // Organizations (projects, segments, rules) → areas, creating unknown ones as work areas.
        let organizations = try connection.query("""
            SELECT organization FROM projects WHERE organization IS NOT NULL
            UNION SELECT organization FROM segments WHERE organization IS NOT NULL
            UNION SELECT organization FROM rules WHERE organization IS NOT NULL
            """, [], { $0.string(0) })
        var organizationArea: [String: Int64] = [:]
        for organization in organizations {
            guard let name = TrackerDatabase.nonEmpty(organization) else { continue }
            organizationArea[organization] = try areas.id(named: name, createIn: connection, now: now)
        }
        for (organization, areaID) in organizationArea {
            try connection.run("UPDATE projects SET area_id = ? WHERE area_id IS NULL AND organization = ?",
                               [areaID, organization], cache: false)
            try connection.run("UPDATE rules SET area_id = ? WHERE area_id IS NULL AND organization = ?",
                               [areaID, organization], cache: false)
        }

        // Segments: area of the project, else of the organization.
        try connection.run("""
            UPDATE segments
            SET area_id = (SELECT p.area_id FROM projects p WHERE p.id = segments.project_id)
            WHERE area_id IS NULL AND project_id IS NOT NULL
            """, cache: false)
        for (organization, areaID) in organizationArea {
            try connection.run("UPDATE segments SET area_id = ? WHERE area_id IS NULL AND organization = ?",
                               [areaID, organization], cache: false)
        }

        // Entertainment and social media → "Personal Media" (a manual assignment keeps its area).
        let consumption = try areas.existingID(named: Area.legacyConsumptionAreaName)
            ?? areas.id(named: Area.consumptionAreaName, createIn: connection, now: now,
                        template: Area.defaults(createdAt: now).last)
        try connection.run("""
            UPDATE segments SET area_id = ?
            WHERE category_id IN ('entertainment', 'social') AND is_privacy_zone = 0
              AND (area_id IS NULL OR source <> 'manual')
            """, [consumption], cache: false)

        // Category → activity where the activity is unknown.
        for activity in ActivityType.allCases where activity != .other {
            let categories = BuiltInCategory.all.map(\.id).filter { ActivityType.implied(byCategory: $0) == activity }
            guard !categories.isEmpty else { continue }
            let list = categories.map { "'\($0)'" }.joined(separator: ", ")
            try connection.run("""
                UPDATE segments SET activity_type = ?
                WHERE activity_type = 'other' AND category_id IN (\(list))
                """, [activity.rawValue], cache: false)
        }
        // Entertainment/social always counts as consumption.
        try connection.run("""
            UPDATE segments SET activity_type = 'consumption'
            WHERE category_id IN ('entertainment', 'social') AND source <> 'manual'
            """, cache: false)

        try copyTopics(connection)
    }

    /// Copies still-present topics of LLM-classified segments into `segments.topic`, sanitized and capped.
    /// Conservative: a detail topic that is a search query ("Search: …", formerly "Suche: …") or whose words all come from the window
    /// title is (or may be) the rule engine's title fallback, not an AI topic, and is skipped – window titles
    /// must never become permanent.
    static func copyTopics(_ connection: SQLiteConnection) throws {
        let rows = try connection.query("""
            SELECT s.id, d.topic, d.window_title FROM segments s
            JOIN segment_details d ON d.segment_id = s.id
            WHERE s.topic IS NULL AND s.is_privacy_zone = 0 AND s.source = 'llm' AND d.topic IS NOT NULL
              AND d.topic NOT LIKE 'Search:%' AND d.topic NOT LIKE 'Suche:%'
            """, [], { row -> (Int64, String)? in
                guard let raw = row.string(1), !isTitleDerived(raw, windowTitle: row.string(2)),
                      let topic = TopicSanitizer.persistent(raw)
                else { return nil }
                return (row.int64(0), topic)
            })
        for (id, topic) in rows {
            try connection.run("UPDATE segments SET topic = ? WHERE id = ?", [topic, id], cache: false)
        }
    }

    /// True if every word of `topic` occurs in `windowTitle` (case- and diacritic-insensitive). The last word may
    /// be cut off, as the title fallback is truncated. Catches the normalized title (without app suffix, unread
    /// counters, markers or extra whitespace) and any excerpt of it.
    static func isTitleDerived(_ topic: String, windowTitle: String?) -> Bool {
        guard let windowTitle else { return false }
        let topicWords = words(topic)
        guard let last = topicWords.last else { return true }
        let titleWords = words(windowTitle)
        let known = Set(titleWords)
        return topicWords.dropLast().allSatisfy(known.contains) && titleWords.contains { $0.hasPrefix(last) }
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }
}

/// Finds areas by name (case- and umlaut-insensitive), creating missing ones.
struct AreaLookup {
    private var byName: [String: Int64] = [:]
    private var nextSortOrder = 0

    init(_ connection: SQLiteConnection) throws {
        let rows = try connection.query("SELECT id, name, sort_order FROM areas", [], { row in
            (row.int64(0), row.string(1) ?? "", row.int(2))
        })
        for (id, name, sortOrder) in rows {
            byName[TrackerDatabase.foldedProjectName(name)] = id
            nextSortOrder = max(nextSortOrder, sortOrder + 1)
        }
    }

    func existingID(named name: String) -> Int64? {
        byName[TrackerDatabase.foldedProjectName(name)]
    }

    /// Id of the area named `name`; creates a work area (or `template`) if missing.
    mutating func id(named name: String, createIn connection: SQLiteConnection, now: Date, template: Area? = nil) throws -> Int64 {
        if let id = existingID(named: name) { return id }
        var area = template ?? Area(
            name: name,
            colorHex: Area.palette[byName.count % Area.palette.count],
            symbol: "folder",
            kind: .work,
            productivity: .productive,
            createdAt: now
        )
        area.name = name
        area.sortOrder = nextSortOrder
        area.createdAt = now
        let id = try SchemaV2.insertArea(connection, area)
        byName[TrackerDatabase.foldedProjectName(name)] = id
        nextSortOrder += 1
        return id
    }
}
