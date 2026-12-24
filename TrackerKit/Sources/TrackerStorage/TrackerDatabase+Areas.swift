import Foundation
import TrackerCore

// MARK: - Areas ("Areas")

extension TrackerDatabase {
    /// All areas in their display order; archived ones only with `includeArchived`.
    public func areas(includeArchived: Bool = false) throws -> [Area] {
        try sync { connection in
            try connection.query(includeArchived ? AreaSQL.all : AreaSQL.active, [], Self.makeArea)
        }
    }

    /// The area with this id, or `nil`.
    public func area(id: Int64) throws -> Area? {
        try sync { connection in try connection.queryFirst(AreaSQL.byID, [id], Self.makeArea) }
    }

    /// The area with this name (case- and umlaut-insensitive, trimmed), or `nil`.
    public func area(named name: String) throws -> Area? {
        guard let name = Self.normalizedProjectName(name) else { return nil }
        return try sync { connection in try findArea(connection, named: name) }
    }

    /// Stores a new area (with its catch-all project "Other") at the end of the order and returns it with
    /// its id (`area.id` and `sortOrder` are ignored).
    /// Throws `invalidArgument` for an empty or already used name.
    @discardableResult
    public func insertArea(_ area: Area) throws -> Area {
        guard let name = Self.normalizedProjectName(area.name) else {
            throw TrackerDatabaseError.invalidArgument("area name must not be empty")
        }
        return try sync { connection in
            try connection.transaction {
                if try findArea(connection, named: name) != nil {
                    throw TrackerDatabaseError.invalidArgument("an area with this name already exists")
                }
                var stored = area
                stored.name = name
                stored.sortOrder = try connection.queryFirst(AreaSQL.nextSortOrder) { $0.int(0) } ?? 0
                let id = try SchemaV2.insertArea(connection, stored)
                stored.id = id
                try SchemaV3.catchAllID(connection, areaID: id, now: area.createdAt)
                return stored
            }
        }
    }

    /// Saves name, color, symbol, kind, productivity, order and archive flag of an existing area (`area.id` required).
    /// A rename also renames the legacy organization in rules, projects and segments.
    /// Throws `invalidArgument` if another area already has the same name.
    public func updateArea(_ area: Area) throws {
        guard let id = area.id else { throw TrackerDatabaseError.invalidArgument("area has no id") }
        guard let name = Self.normalizedProjectName(area.name) else {
            throw TrackerDatabaseError.invalidArgument("area name must not be empty")
        }
        try sync { connection in
            try connection.transaction {
                if let existing = try findArea(connection, named: name), existing.id != id {
                    throw TrackerDatabaseError.invalidArgument("an area with this name already exists")
                }
                guard let previous = try connection.queryFirst(AreaSQL.byID, [id], Self.makeArea) else {
                    throw TrackerDatabaseError.notFound("area")
                }
                let changed = try connection.run(AreaSQL.update, [
                    name, area.colorHex, area.symbol, area.kind.rawValue, area.productivity.rawValue,
                    area.sortOrder, area.isArchived, id,
                ])
                guard changed == 1 else { throw TrackerDatabaseError.notFound("area") }
                // Renamed: the legacy organization of rules, projects and segments follows, so lookups of the area
                // by organization name (new folder projects, profile organizations) keep finding it.
                if previous.name != name {
                    try connection.run("UPDATE rules SET organization = ? WHERE organization = ?", [name, previous.name])
                    try connection.run("UPDATE projects SET organization = ? WHERE organization = ?", [name, previous.name])
                    try connection.run("UPDATE segments SET organization = ? WHERE organization = ?", [name, previous.name])
                }
            }
        }
    }

    /// Archives or restores an area. Its projects and segments keep the reference.
    public func setAreaArchived(id: Int64, _ archived: Bool) throws {
        try sync { connection in
            guard try connection.run(AreaSQL.setArchived, [archived, id]) == 1 else {
                throw TrackerDatabaseError.notFound("area")
            }
        }
    }

    /// Sets the display order: the given ids get 0, 1, 2, … (unknown ids are ignored, others keep their value).
    public func reorderAreas(_ ids: [Int64]) throws {
        try sync { connection in
            try connection.transaction {
                for (index, id) in ids.enumerated() {
                    try connection.run(AreaSQL.setSortOrder, [index, id])
                }
            }
        }
    }

    /// Whether any recorded segment belongs to the area (then it can only be archived, not deleted).
    public func hasRecordedTime(areaID: Int64) throws -> Bool {
        try sync { connection in
            try connection.queryFirst(AreaSQL.hasSegments, [areaID]) { $0.int(0) } != nil
        }
    }

    /// Deletes an area without recorded time, together with its catch-all project. Its other projects and
    /// rules lose the area ("Unassigned").
    /// Throws `invalidArgument` if segments belong to the area (archive it instead), `notFound` if it is missing.
    public func deleteArea(id: Int64) throws {
        try sync { connection in
            try connection.transaction {
                if try connection.queryFirst(AreaSQL.hasSegments, [id], { $0.int(0) }) != nil {
                    throw TrackerDatabaseError.invalidArgument("the area has recorded time")
                }
                if let catchAll = try connection.queryFirst(ProjectSQL.catchAllOfArea, [id], Self.makeProject), let catchAllID = catchAll.id {
                    // Rules must not create the project again by its name.
                    for ruleID in try ruleIDs(connection, naming: catchAll.name) {
                        try connection.run("UPDATE rules SET project_name = NULL WHERE id = ?", [ruleID])
                    }
                    try connection.run(ProjectSQL.delete, [catchAllID])
                }
                // Explicit, so it does not depend on the foreign key action.
                try connection.run("UPDATE projects SET area_id = NULL WHERE area_id = ?", [id])
                try connection.run("UPDATE rules SET area_id = NULL WHERE area_id = ?", [id])
                guard try connection.run(AreaSQL.delete, [id]) == 1 else { throw TrackerDatabaseError.notFound("area") }
            }
        }
    }

    // MARK: - Internal

    func findArea(_ connection: SQLiteConnection, named name: String) throws -> Area? {
        let folded = Self.foldedProjectName(name)
        return try connection.query(AreaSQL.all, [], Self.makeArea).first { Self.foldedProjectName($0.name) == folded }
    }

    /// Id of the area whose name equals the (legacy) organization, or `nil`. Must be called with the lock held.
    func areaID(_ connection: SQLiteConnection, forOrganization organization: String?) throws -> Int64? {
        guard let name = Self.normalizedProjectName(organization) else { return nil }
        return try findArea(connection, named: name)?.id
    }

    static func makeArea(_ row: SQLiteRow) -> Area {
        Area(
            id: row.int64(0),
            name: row.string(1) ?? "",
            colorHex: row.string(2) ?? Area.unassignedColorHex,
            symbol: row.string(3) ?? "folder",
            kind: row.string(4).flatMap(Scope.init(rawValue:)) ?? .personal,
            productivity: row.string(5).flatMap(Productivity.init(rawValue:)) ?? .neutral,
            sortOrder: row.int(6),
            isArchived: row.bool(7),
            createdAt: row.date(8)
        )
    }
}

enum AreaSQL {
    private static let columns = """
        SELECT id, name, color, symbol, kind, productivity, sort_order, archived, created_at FROM areas
        """
    static let all = columns + " ORDER BY sort_order, id"
    static let active = columns + " WHERE archived = 0 ORDER BY sort_order, id"
    static let byID = columns + " WHERE id = ?"
    static let nextSortOrder = "SELECT COALESCE(MAX(sort_order) + 1, 0) FROM areas"
    static let insert = """
        INSERT INTO areas (name, color, symbol, kind, productivity, sort_order, archived, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        """
    static let update = """
        UPDATE areas SET name = ?, color = ?, symbol = ?, kind = ?, productivity = ?, sort_order = ?, archived = ?
        WHERE id = ?
        """
    static let setArchived = "UPDATE areas SET archived = ? WHERE id = ?"
    static let setSortOrder = "UPDATE areas SET sort_order = ? WHERE id = ?"
    static let hasSegments = "SELECT 1 FROM segments WHERE area_id = ? LIMIT 1"
    static let delete = "DELETE FROM areas WHERE id = ?"
}
