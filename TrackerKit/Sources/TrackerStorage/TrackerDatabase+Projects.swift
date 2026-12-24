import Foundation
import TrackerCore

// MARK: - Projects

extension TrackerDatabase {
    /// All projects ordered by name; archived ones only with `includeArchived`.
    public func projects(includeArchived: Bool = false) throws -> [Project] {
        try sync { connection in
            try connection.query(includeArchived ? ProjectSQL.all : ProjectSQL.active, [], Self.makeProject)
        }
    }

    /// The project with this name (case-insensitive, also for umlauts; whitespace-trimmed), or `nil`.
    public func project(named name: String) throws -> Project? {
        guard let name = Self.normalizedProjectName(name) else { return nil }
        return try sync { connection in try findProject(connection, named: name) }
    }

    /// The project with this id, or `nil`.
    public func project(id: Int64) throws -> Project? {
        try sync { connection in try connection.queryFirst(ProjectSQL.byID, [id], Self.makeProject) }
    }

    /// Returns the project with this name (case-insensitive), creating it with `organization` if missing.
    /// An existing project is returned unchanged (its organization is not overwritten).
    @discardableResult
    public func upsertProject(name: String, organization: String?, now: Date = Date()) throws -> Project {
        guard Self.normalizedProjectName(name) != nil else {
            throw TrackerDatabaseError.invalidArgument("project name must not be empty")
        }
        return try sync { connection in
            try connection.transaction {
                guard let id = try resolveProjectID(connection, name: name, organization: organization, now: now),
                      let project = try connection.queryFirst(ProjectSQL.byID, [id], Self.makeProject)
                else { throw TrackerDatabaseError.notFound("project") }
                return project
            }
        }
    }

    /// Stores a new project with all fields and returns it with its id (`project.id` is ignored).
    /// Throws `invalidArgument` for an empty or already used name.
    @discardableResult
    public func insertProject(_ project: Project) throws -> Project {
        guard let name = Self.normalizedProjectName(project.name) else {
            throw TrackerDatabaseError.invalidArgument("project name must not be empty")
        }
        var stored = project
        stored.name = name
        stored.isCatchAll = false
        let bindings = try Self.projectBindings(stored)
        return try sync { connection in
            try connection.transaction {
                if try findProject(connection, named: name) != nil {
                    throw TrackerDatabaseError.invalidArgument("a project with this name already exists")
                }
                try connection.run(ProjectSQL.insertFull, bindings + [project.createdAt])
                stored.id = connection.lastInsertRowID
                return stored
            }
        }
    }

    /// Saves all fields of an existing project (`project.id` required): name, organization, area, color,
    /// detection hints, notes and archive flag.
    ///
    /// A rename keeps every reference working: rules naming the old project get the new name, and the old name
    /// becomes a folder hint, so a folder or repository with that name still maps to this project instead of
    /// creating it again.
    /// Throws `invalidArgument` if another project already has the (case-insensitively) same name, or if an area's
    /// catch-all project would be renamed, moved or archived.
    public func updateProject(_ project: Project) throws {
        guard let id = project.id else { throw TrackerDatabaseError.invalidArgument("project has no id") }
        guard let name = Self.normalizedProjectName(project.name) else {
            throw TrackerDatabaseError.invalidArgument("project name must not be empty")
        }
        try sync { connection in
            try connection.transaction {
                if let existing = try findProject(connection, named: name), existing.id != id {
                    throw TrackerDatabaseError.invalidArgument("a project with this name already exists")
                }
                guard let previous = try connection.queryFirst(ProjectSQL.byID, [id], Self.makeProject) else {
                    throw TrackerDatabaseError.notFound("project")
                }
                if previous.isCatchAll, name != previous.name || project.areaID != previous.areaID || project.isArchived {
                    throw TrackerDatabaseError.invalidArgument("the catch-all project of an area is fixed")
                }
                var stored = project
                stored.name = name
                if Self.foldedProjectName(previous.name) != Self.foldedProjectName(name) {
                    try renameRuleProject(connection, from: previous.name, to: name)
                    if !stored.folders.contains(where: { Self.foldedProjectName($0) == Self.foldedProjectName(previous.name) }) {
                        stored.folders.append(previous.name)
                    }
                }
                let changed = try connection.run(ProjectSQL.update, try Self.projectBindings(stored) + [id])
                guard changed == 1 else { throw TrackerDatabaseError.notFound("project") }
            }
        }
    }

    /// Rules that name `old` (case- and umlaut-insensitive) name `new` instead. Must be called with the lock held.
    func renameRuleProject(_ connection: SQLiteConnection, from old: String, to new: String) throws {
        let folded = Self.foldedProjectName(old)
        let ids = try connection.query("SELECT id, project_name FROM rules WHERE project_name IS NOT NULL", []) { row in
            (row.int64(0), row.string(1) ?? "")
        }
        for (ruleID, projectName) in ids where Self.foldedProjectName(projectName) == folded {
            try connection.run("UPDATE rules SET project_name = ? WHERE id = ?", [new, ruleID])
        }
    }

    /// Ids of rules that name this project (case- and umlaut-insensitive). Must be called with the lock held.
    func ruleIDs(_ connection: SQLiteConnection, naming project: String) throws -> [Int64] {
        let folded = Self.foldedProjectName(project)
        return try connection.query("SELECT id, project_name FROM rules WHERE project_name IS NOT NULL", []) { row in
            (row.int64(0), row.string(1) ?? "")
        }
        .filter { Self.foldedProjectName($0.1) == folded }
        .map(\.0)
    }

    /// Projects of one area (archived ones only with `includeArchived`), ordered by name.
    public func projects(inArea areaID: Int64, includeArchived: Bool = false) throws -> [Project] {
        try projects(includeArchived: includeArchived).filter { $0.areaID == areaID }
    }

    /// Moves a project to another area (`nil` = "Unassigned") and takes its recorded time along: its
    /// segments in its previous area (or without area) and the rules naming it get the new area. Segments the
    /// project collected in other areas stay there. An area's catch-all project cannot be moved. The legacy organization follows: the area
    /// name for a work area, else `nil`.
    /// Returns the updated project.
    @discardableResult
    public func moveProject(id: Int64, toArea areaID: Int64?) throws -> Project {
        try sync { connection in
            try connection.transaction {
                guard var project = try connection.queryFirst(ProjectSQL.byID, [id], Self.makeProject) else {
                    throw TrackerDatabaseError.notFound("project")
                }
                guard !project.isCatchAll else {
                    throw TrackerDatabaseError.invalidArgument("the catch-all project of an area is fixed")
                }
                let previousAreaID = project.areaID
                var organization: String?
                if let areaID {
                    guard let area = try connection.queryFirst(AreaSQL.byID, [areaID], Self.makeArea) else {
                        throw TrackerDatabaseError.notFound("area")
                    }
                    organization = area.kind == .work ? area.name : nil
                }
                project.areaID = areaID
                project.organization = organization
                try connection.run(ProjectSQL.update, try Self.projectBindings(project) + [id])
                try connection.run(
                    """
                    UPDATE segments SET area_id = ?, organization = ?
                    WHERE project_id = ? AND (area_id IS ? OR area_id IS NULL)
                    """,
                    [areaID, organization, id, previousAreaID]
                )
                // Rules for this project carry its area (a rule's area wins over the project's in the rule engine).
                for ruleID in try ruleIDs(connection, naming: project.name) {
                    try connection.run("UPDATE rules SET area_id = ?, organization = ? WHERE id = ?", [areaID, organization, ruleID])
                }
                return project
            }
        }
    }

    /// Deletes a project. Its segments keep their time and area and move to the area's catch-all project (without
    /// area they lose the project reference). A catch-all project cannot be deleted.
    public func deleteProject(id: Int64) throws {
        try sync { connection in
            try connection.transaction {
                if try connection.queryFirst(ProjectSQL.byID, [id], Self.makeProject)?.isCatchAll == true {
                    throw TrackerDatabaseError.invalidArgument("the catch-all project of an area is fixed")
                }
                try connection.run(ProjectSQL.refileUnderCatchAll, [id])
                try connection.run(ProjectSQL.delete, [id])
            }
        }
    }

    // MARK: - Internal

    /// Id of the project named `name` (case-insensitive), creating it if needed; `nil` for an empty name.
    /// A name that is a folder hint of a project (a renamed project keeps its old name as one) resolves to that
    /// project, so a stale classification with the old name does not create the project again.
    /// Must be called with the lock held.
    func resolveProjectID(_ connection: SQLiteConnection, name: String?, organization: String?, now: Date = Date()) throws -> Int64? {
        guard let name = Self.normalizedProjectName(name) else { return nil }
        if let existing = try findProject(connection, named: name) {
            return existing.id
        }
        if let aliased = try findProject(connection, withFolderHint: name) {
            return aliased.id
        }
        let areaID = try areaID(connection, forOrganization: organization)
        try connection.run(ProjectSQL.insert, [name, Self.nonEmpty(organization), areaID, "[]", false, now])
        return connection.lastInsertRowID
    }

    /// SQLite's NOCASE only folds ASCII, so names with umlauts fall back to a Swift comparison.
    func findProject(_ connection: SQLiteConnection, named name: String) throws -> Project? {
        if let project = try connection.queryFirst(ProjectSQL.byName, [name], Self.makeProject) {
            return project
        }
        guard name.unicodeScalars.contains(where: { !$0.isASCII }) else { return nil }
        let folded = Self.foldedProjectName(name)
        return try connection.query(ProjectSQL.all, [], Self.makeProject).first {
            Self.foldedProjectName($0.name) == folded
        }
    }

    /// The project with a folder name (not a path) equal to `name`, active projects first. Must be called with
    /// the lock held.
    func findProject(_ connection: SQLiteConnection, withFolderHint name: String) throws -> Project? {
        let folded = Self.foldedProjectName(name)
        let matches = try connection.query(ProjectSQL.all, [], Self.makeProject).filter { project in
            project.folders.contains { folder in
                !folder.contains("/") && !folder.hasPrefix("~") && Self.foldedProjectName(folder.trimmingCharacters(in: .whitespacesAndNewlines)) == folded
            }
        }
        return matches.first { !$0.isArchived } ?? matches.first
    }

    /// Trimmed, NFC-normalized name (folder names from the file system may be decomposed), `nil` if empty.
    static func normalizedProjectName(_ name: String?) -> String? {
        guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed.precomposedStringWithCanonicalMapping
    }

    static func foldedProjectName(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Bindings in the column order of `ProjectSQL.update` (without the id).
    static func projectBindings(_ project: Project) throws -> [any SQLBindable] {
        [
            project.name, Self.nonEmpty(project.organization), project.areaID, Self.nonEmpty(project.colorHex),
            try JSONColumn.encode(Self.cleanList(project.keywords)),
            try JSONColumn.encode(Self.cleanList(project.folders)),
            try JSONColumn.encode(Self.cleanList(project.domains)),
            try JSONColumn.encode(Self.cleanList(project.calendarKeywords)),
            Self.nonEmpty(project.notes), project.isArchived,
        ]
    }

    /// Trimmed, non-empty entries without case-insensitive duplicates, in their original order.
    static func cleanList(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.compactMap { value in
            guard let trimmed = nonEmpty(value), seen.insert(foldedProjectName(trimmed)).inserted else { return nil }
            return trimmed
        }
    }

    static func makeProject(_ row: SQLiteRow) -> Project {
        Project(
            id: row.int64(0),
            name: row.string(1) ?? "",
            organization: row.string(2),
            areaID: row.isNull(6) ? nil : row.int64(6),
            colorHex: row.string(7),
            keywords: JSONColumn.decode([String].self, from: row.string(3)) ?? [],
            folders: JSONColumn.decode([String].self, from: row.string(8)) ?? [],
            domains: JSONColumn.decode([String].self, from: row.string(9)) ?? [],
            calendarKeywords: JSONColumn.decode([String].self, from: row.string(10)) ?? [],
            notes: row.string(11),
            isArchived: row.bool(4),
            isCatchAll: row.bool(12),
            createdAt: row.date(5)
        )
    }
}

enum ProjectSQL {
    private static let columns = """
        SELECT id, name, organization, keywords, archived, created_at, area_id, color, folders, domains,
               calendar_keywords, notes, is_catch_all
        FROM projects
        """

    static let all = columns + " ORDER BY name COLLATE NOCASE, id"
    static let active = columns + " WHERE archived = 0 ORDER BY name COLLATE NOCASE, id"
    static let byID = columns + " WHERE id = ?"
    /// `name` has `COLLATE NOCASE`, so `=` is case-insensitive for ASCII.
    static let byName = columns + " WHERE name = ? LIMIT 1"
    static let catchAllOfArea = columns + " WHERE area_id = ? AND is_catch_all = 1"
    static let insert = """
        INSERT INTO projects (name, organization, area_id, keywords, archived, created_at) VALUES (?, ?, ?, ?, ?, ?)
        """
    static let insertFull = """
        INSERT INTO projects (name, organization, area_id, color, keywords, folders, domains, calendar_keywords,
                              notes, archived, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """
    static let update = """
        UPDATE projects
        SET name = ?, organization = ?, area_id = ?, color = ?, keywords = ?, folders = ?, domains = ?,
            calendar_keywords = ?, notes = ?, archived = ?
        WHERE id = ?
        """
    static let delete = "DELETE FROM projects WHERE id = ?"
    static let refileUnderCatchAll = """
        UPDATE segments
        SET project_id = (SELECT p.id FROM projects p WHERE p.area_id = segments.area_id AND p.is_catch_all = 1)
        WHERE project_id = ?
        """
    static let catchAllArea = "SELECT area_id FROM projects WHERE id = ? AND is_catch_all = 1"
}
