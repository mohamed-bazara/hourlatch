import Foundation

/// JSON text columns (rule matchers, project keywords, cached classifications).
enum JSONColumn {
    static func encode<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            return String(decoding: try encoder.encode(value), as: UTF8.self)
        } catch {
            throw TrackerDatabaseError(kind: .encoding, message: "JSON encoding of \(T.self) failed")
        }
    }

    /// `nil` for a missing or undecodable value (e.g. written by a newer version).
    static func decode<T: Decodable>(_ type: T.Type, from text: String?) -> T? {
        guard let text else { return nil }
        return try? JSONDecoder().decode(type, from: Data(text.utf8))
    }
}
