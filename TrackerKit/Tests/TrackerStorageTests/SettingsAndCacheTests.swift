import Foundation
import Testing
import TrackerCore
@testable import TrackerStorage

@Suite("Settings and key/values")
struct SettingsTests {
    @Test("Defaults when nothing is stored, round trip after saving")
    func roundTrip() throws {
        let db = try TrackerDatabase.inMemory()
        #expect(try db.loadSettings() == TrackerSettings())

        var settings = TrackerSettings()
        settings.distractionThreshold = 90
        settings.dayBoundaryHour = 4
        settings.ocrEnabled = false
        settings.projectRoots = ["~/Documents/Agency"]
        settings.browserProfiles.append(BrowserProfileRule(profileName: "Client", scope: .work, organization: "Agency", defaultProject: "Client – General"))
        settings.privacyZones.domains.append("meine-bank.de")
        try db.saveSettings(settings)
        #expect(try db.loadSettings() == settings)

        settings.backupKeepCount = 7
        try db.saveSettings(settings)
        #expect(try db.loadSettings() == settings)
    }

    @Test("Settings saved by an older version are merged over the defaults")
    func partialSettings() throws {
        let db = try TrackerDatabase.inMemory()
        try db.sync { connection in
            try connection.run("INSERT INTO settings (key, value) VALUES ('settings', ?)", [Data(#"{"idleAwayThreshold": 240}"#.utf8)])
        }
        var expected = TrackerSettings()
        expected.idleAwayThreshold = 240
        #expect(try db.loadSettings() == expected)
    }

    @Test("String and date values")
    func values() throws {
        let db = try TrackerDatabase.inMemory()
        #expect(try db.value(forKey: "foo") == nil)
        try db.setValue("bar", forKey: "foo")
        #expect(try db.value(forKey: "foo") == "bar")
        try db.setValue("baz", forKey: "foo")
        #expect(try db.value(forKey: "foo") == "baz")
        try db.setValue(nil, forKey: "foo")
        #expect(try db.value(forKey: "foo") == nil)

        let date = Date(timeIntervalSince1970: 1_760_000_123.5)
        try db.setDate(date, forKey: TrackerDatabase.SettingsKey.lastBackupAt)
        #expect(try db.date(forKey: TrackerDatabase.SettingsKey.lastBackupAt) == date)
        try db.setDate(nil, forKey: TrackerDatabase.SettingsKey.lastBackupAt)
        #expect(try db.date(forKey: TrackerDatabase.SettingsKey.lastBackupAt) == nil)

        #expect {
            try db.setValue("{}", forKey: TrackerDatabase.SettingsKey.settings)
        } throws: { ($0 as? TrackerDatabaseError)?.kind == .invalidArgument }
    }
}

@Suite("LLM cache")
struct LLMCacheTests {
    static let key = ContextKey(bundleID: "com.google.Chrome", domain: "example.com", projectHint: nil, browserProfile: "Agency", title: "Geheimer Titel")

    @Test("Cache keys are SHA-256 hex, deterministic and never contain the title")
    func keys() {
        let hash = TrackerDatabase.cacheKey(for: Self.key)
        #expect(hash.count == 64)
        #expect(hash.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        #expect(TrackerDatabase.cacheKey(for: Self.key) == hash)
        #expect(!hash.contains("Geheimer"))

        var other = Self.key
        other.title = "Anderer Titel"
        #expect(TrackerDatabase.cacheKey(for: other) != hash)

        // nil and "" differ; shifting text between fields changes the key.
        let nilTitle = ContextKey(bundleID: "a", domain: nil, projectHint: nil, browserProfile: nil, title: nil)
        let emptyTitle = ContextKey(bundleID: "a", domain: nil, projectHint: nil, browserProfile: nil, title: "")
        #expect(TrackerDatabase.cacheKey(for: nilTitle) != TrackerDatabase.cacheKey(for: emptyTitle))
        let shiftedA = ContextKey(bundleID: "a", domain: "bc", projectHint: nil, browserProfile: nil, title: nil)
        let shiftedB = ContextKey(bundleID: "ab", domain: "c", projectHint: nil, browserProfile: nil, title: nil)
        #expect(TrackerDatabase.cacheKey(for: shiftedA) != TrackerDatabase.cacheKey(for: shiftedB))
    }

    @Test("Store, replace, read with age limit")
    func roundTrip() throws {
        let db = try TrackerDatabase.inMemory()
        let key = TrackerDatabase.cacheKey(for: Self.key)
        #expect(try db.cachedClassification(forKey: key) == nil)

        let first = Fixture.classification(category: BuiltInCategory.research.id, project: "Client Portal", organization: "Agency", activity: .research, confidence: 0.7, source: .llm, topic: "Research: X", needsReview: true)
        try db.cacheClassification(first, forKey: key, now: Fixture.at(0))
        #expect(try db.cachedClassification(forKey: key) == first)
        #expect(try db.cachedClassification(forKey: key, notBefore: Fixture.at(1)) == nil)

        let second = Fixture.classification(category: BuiltInCategory.coding.id, source: .llm)
        try db.cacheClassification(second, forKey: key, now: Fixture.at(10))
        #expect(try db.cachedClassification(forKey: key, notBefore: Fixture.at(5)) == second)
        #expect(try db.rowCount("llm_cache") == 1)
    }

    @Test("Raw strings are refused as cache keys")
    func rawKeysRefused() throws {
        let db = try TrackerDatabase.inMemory()
        #expect {
            try db.cacheClassification(Fixture.classification(), forKey: "Geheimer Titel")
        } throws: { ($0 as? TrackerDatabaseError)?.kind == .invalidArgument }
        #expect(try db.cachedClassification(forKey: "Geheimer Titel") == nil)
        #expect(try db.rowCount("llm_cache") == 0)
    }

    @Test("clearLLMCache deletes every entry and overwrites the topics on disk")
    func clearAll() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("tracker.sqlite")
        let marker = "BANKTHEMA-\(UUID().uuidString)"
        let db = try TrackerDatabase(url: url)
        for title in ["a", "b"] {
            let key = TrackerDatabase.cacheKey(for: ContextKey(bundleID: "x", domain: nil, projectHint: nil, browserProfile: nil, title: title))
            try db.cacheClassification(Fixture.classification(topic: "\(marker) \(title)"), forKey: key)
        }
        try db.checkpoint()
        #expect(try fileContains(url, marker))

        #expect(try db.clearLLMCache() == 2)
        #expect(try db.rowCount("llm_cache") == 0)
        #expect(try !fileContains(url, marker))
        #expect(try db.clearLLMCache() == 0)
    }
}
