import CryptoKit
import Foundation
import TrackerCore

// MARK: - LLM result cache (24 h, keyed by a hash – never by the title itself)
// v2: answers carry area, project and activity from the area-aware prompt (docs/11); v1 entries are ignored.

extension TrackerDatabase {
    /// SHA-256 hex (64 lowercase characters) of a canonical, length-prefixed encoding of the context key.
    /// The raw title never leaves memory; only this hash is stored.
    public static func cacheKey(for key: ContextKey) -> String {
        var canonical = "ptt.llm-cache.v2"
        for field in [key.bundleID, key.domain, key.projectHint, key.browserProfile, key.title] {
            canonical += "|"
            if let field {
                canonical += "\(field.utf8.count):\(field)"
            } else {
                canonical += "-"
            }
        }
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.map { byte in
            let hex = String(byte, radix: 16)
            return byte < 16 ? "0" + hex : hex
        }.joined()
    }

    /// The cached classification for a key from ``cacheKey(for:)``, or `nil`.
    /// With `notBefore`, older entries are ignored (they are deleted by the next purge anyway).
    public func cachedClassification(forKey key: String, notBefore: Date? = nil) throws -> Classification? {
        guard Self.isValidCacheKey(key) else { return nil }
        let row = try sync { connection in
            try connection.queryFirst(LLMCacheSQL.select, [key]) { row in
                (json: row.string(0), createdAt: row.date(1))
            }
        }
        guard let row else { return nil }
        if let notBefore, row.createdAt < notBefore { return nil }
        return JSONColumn.decode(Classification.self, from: row.json)
    }

    /// Stores (or replaces) a classification under a key from ``cacheKey(for:)``.
    /// Any other key is refused (`invalidArgument`) so raw titles cannot end up as keys.
    public func cacheClassification(_ classification: Classification, forKey key: String, now: Date = Date()) throws {
        guard Self.isValidCacheKey(key) else {
            throw TrackerDatabaseError.invalidArgument("cache key must be a SHA-256 hex digest from cacheKey(for:)")
        }
        let json = try JSONColumn.encode(classification)
        try sync { connection in
            try connection.run(LLMCacheSQL.upsert, [key, json, now])
        }
    }

    /// Deletes every cached classification (e.g. after a privacy zone was added: the hashed keys cannot be
    /// mapped back to sites, so all topics go). Truncates the WAL so the deleted topics do not linger there.
    /// Returns the number of deleted entries.
    @discardableResult
    public func clearLLMCache() throws -> Int {
        try sync { connection in
            let deleted = try connection.run(LLMCacheSQL.deleteAll)
            try connection.checkpointTruncate()
            return deleted
        }
    }

    static func isValidCacheKey(_ key: String) -> Bool {
        key.utf8.count == 64 && key.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }
}

enum LLMCacheSQL {
    static let select = "SELECT classification, created_at FROM llm_cache WHERE key = ?"
    static let deleteAll = "DELETE FROM llm_cache"
    static let upsert = """
        INSERT INTO llm_cache (key, classification, created_at) VALUES (?, ?, ?)
        ON CONFLICT (key) DO UPDATE SET classification = excluded.classification, created_at = excluded.created_at
        """
}
