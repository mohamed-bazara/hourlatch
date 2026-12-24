import Foundation
import TrackerCore

// MARK: - Presence intervals (idle, locked, asleep, meeting, background work)

extension TrackerDatabase {
    /// Inserts a presence interval and returns its id (`interval.id` is ignored).
    @discardableResult
    public func insertPresence(_ interval: PresenceInterval) throws -> Int64 {
        try sync { connection in
            try connection.run(PresenceSQL.insert, [interval.kind.rawValue, interval.start, interval.end, interval.label])
            noteSpan(.presence, start: interval.start, end: interval.end)
            return connection.lastInsertRowID
        }
    }

    /// Moves the end of a running presence interval.
    public func updatePresenceEnd(id: Int64, end: Date) throws {
        try sync { connection in
            guard let start = try connection.queryFirst(PresenceSQL.updateEnd, [end, id], { $0.date(0) }) else {
                throw TrackerDatabaseError.notFound("presence interval")
            }
            noteSpan(.presence, start: start, end: end)
        }
    }

    /// Presence intervals overlapping `[from, to)`, ordered by start. Rows of unknown kind are skipped.
    public func presence(from: Date, to: Date) throws -> [PresenceInterval] {
        try sync { connection in
            let lower = try lowerStartBound(connection, .presence, from: from)
            return try connection.query(PresenceSQL.range, [lower, to, from]) { row in
                guard let kind = row.string(1).flatMap(PresenceKind.init(rawValue:)) else { return nil }
                return PresenceInterval(id: row.int64(0), kind: kind, start: row.date(2), end: row.date(3), label: row.string(4))
            }
        }
    }

    /// Deletes every presence interval overlapping `[from, to)`. Returns the number of deleted rows.
    @discardableResult
    public func deletePresence(from: Date, to: Date) throws -> Int {
        try sync { connection in
            let lower = try lowerStartBound(connection, .presence, from: from)
            return try connection.run(PresenceSQL.deleteRange, [lower, to, from])
        }
    }
}

enum PresenceSQL {
    static let insert = """
        INSERT INTO presence (kind, start, "end", label) VALUES (?, ?, ?, ?)
        """
    static let updateEnd = """
        UPDATE presence SET "end" = ? WHERE id = ? RETURNING start
        """
    /// Bindings: lower start bound, `to`, `from`.
    static let range = """
        SELECT id, kind, start, "end", label FROM presence
        WHERE start >= ? AND start < ? AND "end" > ?
        ORDER BY start, id
        """
    static let deleteRange = """
        DELETE FROM presence WHERE start >= ? AND start < ? AND "end" > ?
        """
}
