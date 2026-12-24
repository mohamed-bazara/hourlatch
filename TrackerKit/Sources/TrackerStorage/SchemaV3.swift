import Foundation
import TrackerCore

/// v3: every area has exactly one catch-all project ("Other"). Time assigned to an area without a project
/// belongs to it (docs/11-areas.md, "Other").
///
/// Additive only. Project names stay unique across areas (rules and the time model refer to projects by name), so
/// only the first catch-all is stored as "Other", the others as "Other <area>"; the UI shows all of them
/// as "Other" (``Project/displayName``). Running it again changes nothing.
enum SchemaV3 {
    static func migrate(_ connection: SQLiteConnection) throws {
        if try !SchemaV2.hasColumn(connection, table: "projects", column: "is_catch_all") {
            try connection.execute("ALTER TABLE projects ADD COLUMN is_catch_all INTEGER NOT NULL DEFAULT 0")
        }
        try connection.execute("""
            CREATE UNIQUE INDEX IF NOT EXISTS projects_catch_all ON projects(area_id) WHERE is_catch_all = 1
            """)
        try ensureCatchAlls(connection, now: Date())
        try connection.run(fileUnderCatchAll, cache: false)
    }

    /// Segments with an area but no project, or with the catch-all of another area, get their area's catch-all.
    /// Nothing else about them changes; segments without area stay "Unassigned".
    static let fileUnderCatchAll = """
        UPDATE segments
        SET project_id = (SELECT p.id FROM projects p WHERE p.area_id = segments.area_id AND p.is_catch_all = 1)
        WHERE area_id IS NOT NULL
          AND (project_id IS NULL
               OR project_id IN (SELECT p.id FROM projects p WHERE p.is_catch_all = 1 AND p.area_id IS NOT segments.area_id))
        """

    /// Gives every area (archived ones included) its catch-all project.
    static func ensureCatchAlls(_ connection: SQLiteConnection, now: Date) throws {
        for areaID in try connection.query("SELECT id FROM areas ORDER BY sort_order, id", [], { $0.int64(0) }) {
            try catchAllID(connection, areaID: areaID, now: now)
        }
    }

    /// Id of the area's catch-all project. If there is none yet, a project of the area named "Other" or
    /// "Other <area>" becomes it, otherwise it is created.
    @discardableResult
    static func catchAllID(_ connection: SQLiteConnection, areaID: Int64, now: Date) throws -> Int64 {
        if let id = try connection.queryFirst(
            "SELECT id FROM projects WHERE area_id = ? AND is_catch_all = 1", [areaID], { $0.int64(0) }
        ) { return id }
        guard let area = try connection.queryFirst(AreaSQL.byID, [areaID], TrackerDatabase.makeArea) else {
            throw TrackerDatabaseError.notFound("area")
        }
        let fold = TrackerDatabase.foldedProjectName
        let plain = Project.catchAllName
        let qualified = "\(plain) \(area.name)"
        let projects = try connection.query("SELECT id, name, area_id FROM projects ORDER BY id", [], { row in
            (id: row.int64(0), name: fold(row.string(1) ?? ""), areaID: row.isNull(2) ? nil : row.int64(2))
        })

        let legacy = Project.legacyCatchAllName
        for name in [plain, qualified, legacy, "\(legacy) \(area.name)"] {
            guard let existing = projects.first(where: { $0.areaID == areaID && $0.name == fold(name) }) else { continue }
            try connection.run("UPDATE projects SET is_catch_all = 1, archived = 0 WHERE id = ?", [existing.id])
            return existing.id
        }

        let taken = Set(projects.map(\.name))
        var name = plain
        var suffix = 1
        while taken.contains(fold(name)) {
            name = suffix == 1 ? qualified : "\(qualified) \(suffix)"
            suffix += 1
        }
        try connection.run("""
            INSERT INTO projects (name, organization, area_id, keywords, archived, created_at, is_catch_all)
            VALUES (?, ?, ?, '[]', 0, ?, 1)
            """, [name, area.kind == .work ? area.name : nil, areaID, now])
        return connection.lastInsertRowID
    }
}
