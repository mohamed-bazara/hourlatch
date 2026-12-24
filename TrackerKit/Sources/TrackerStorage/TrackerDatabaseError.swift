import Foundation

/// Error thrown by every `TrackerDatabase` operation.
///
/// Messages never contain stored content (titles, URLs …): all values are bound as SQL parameters,
/// and SQLite's own messages only name tables, columns and constraints.
public struct TrackerDatabaseError: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Kind: String, Sendable {
        /// SQLite returned an error; `code` is the (extended) SQLite result code.
        case sqlite
        /// The database was written by a newer app version (`PRAGMA user_version` is too high).
        case unsupportedSchemaVersion
        /// The row to update does not exist.
        case notFound
        /// The caller passed a value the database refuses to store.
        case invalidArgument
        /// Creating, moving or protecting a file failed; `code` is `errno` if known.
        case fileSystem
        /// JSON encoding of a stored value failed.
        case encoding
    }

    public var kind: Kind
    /// SQLite result code, `errno`, or 0.
    public var code: Int32
    public var message: String

    public init(kind: Kind, code: Int32 = 0, message: String) {
        self.kind = kind
        self.code = code
        self.message = message
    }

    public var description: String {
        "TrackerDatabaseError.\(kind.rawValue)(\(code)): \(message)"
    }

    static func notFound(_ what: String) -> TrackerDatabaseError {
        TrackerDatabaseError(kind: .notFound, message: "\(what) not found")
    }

    static func invalidArgument(_ message: String) -> TrackerDatabaseError {
        TrackerDatabaseError(kind: .invalidArgument, message: message)
    }

    static func fileSystem(_ message: String, code: Int32 = 0) -> TrackerDatabaseError {
        TrackerDatabaseError(kind: .fileSystem, code: code, message: message)
    }

    /// Wraps a Foundation file error without exposing anything but its code and description.
    static func fileSystem(_ operation: String, underlying error: Error) -> TrackerDatabaseError {
        let nsError = error as NSError
        return TrackerDatabaseError(kind: .fileSystem, code: Int32(truncatingIfNeeded: nsError.code), message: "\(operation): \(nsError.localizedDescription)")
    }
}
