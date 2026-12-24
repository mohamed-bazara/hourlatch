import Foundation

extension TrackerSettings {
    /// Decodes stored settings on top of the current defaults, so that settings saved by an older
    /// version (missing keys) keep working and new fields get their default value.
    ///
    /// Stored privacy zones replace the default zones as a whole; default entries introduced after the
    /// stored `privacyZonesRevision` (settings without that key count as revision 1) are merged in once.
    public static func decodeMerged(from data: Data) -> TrackerSettings {
        let defaults = TrackerSettings()
        guard
            let defaultData = try? JSONEncoder().encode(defaults),
            var base = (try? JSONSerialization.jsonObject(with: defaultData)) as? [String: Any],
            let stored = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return defaults }

        for (key, value) in stored where base[key] != nil {
            base[key] = value
        }
        guard
            let merged = try? JSONSerialization.data(withJSONObject: base),
            var settings = try? JSONDecoder().decode(TrackerSettings.self, from: merged)
        else { return defaults }

        let storedRevision = (stored["privacyZonesRevision"] as? Int) ?? 1
        if stored["privacyZones"] != nil, storedRevision < PrivacyZones.defaultsRevision {
            settings.privacyZones.addDefaultEntries(after: storedRevision)
        }
        settings.privacyZonesRevision = max(storedRevision, PrivacyZones.defaultsRevision)

        // Settings without a revision count as revision 1. Only the old default is raised, never a value the
        // user chose.
        let storedSettingsRevision = (stored["settingsRevision"] as? Int) ?? 1
        if storedSettingsRevision < 2, settings.llmMinContextDuration == 20 {
            settings.llmMinContextDuration = 30
        }
        settings.settingsRevision = max(storedSettingsRevision, currentSettingsRevision)
        return settings
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}
