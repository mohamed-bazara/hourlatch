import Foundation

/// Apps and sites where the tracker never reads content: no window title, no URL path, no OCR, no LLM.
/// Only "app X / domain Y, category finance" is recorded.
public struct PrivacyZones: Sendable, Equatable, Codable {
    public var bundleIDs: [String]
    /// Case-insensitive exact app names (Safari web apps have random bundle IDs, so match the name too).
    public var appNames: [String]
    /// "sparkasse.de" matches "sparkasse.de" and every subdomain ("banking.sparkasse.de").
    /// An entry may carry a scheme for browser-internal pages ("chrome://settings" matches the host "settings").
    public var domains: [String]
    /// Words that make any host a privacy zone, for banks that run on one domain per institute:
    /// "sparkasse" matches sparkasse-musterstadt.de, berliner-sparkasse.de, sparkasse-koelnbonn.de …
    /// A host is split into parts at "." and "-"; keywords of 5 or more letters match inside a part,
    /// shorter ones ("ksk") only a whole part (ksk-koeln.de).
    public var domainKeywords: [String]

    public init(bundleIDs: [String], appNames: [String], domains: [String], domainKeywords: [String] = []) {
        self.bundleIDs = bundleIDs
        self.appNames = appNames
        self.domains = domains
        self.domainKeywords = domainKeywords
    }

    public static let defaults = PrivacyZones(
        bundleIDs: [
            // Password managers
            "com.apple.Passwords",
            "com.apple.keychainaccess",
            "com.1password.1password",
            "com.agilebits.onepassword7",
            "com.bitwarden.desktop",
            "com.lastpass.LastPass",
            "com.dashlane.dashlanephonefinal",
            "me.proton.pass.electron",
            "org.keepassxc.keepassxc",
        ],
        appNames: [
            // Banking web apps (Safari web apps have random bundle IDs, so they are matched by name)
            "Finom",
            "Qonto",
            "Kontist",
            "Finanzfluss",
            "Finanzfluss Copilot",
            "Finanzguru",
            "Passwörter",
            "Passwords",
            "Schlüsselbundverwaltung",
            "Keychain Access",
            "1Password",
            "Bitwarden",
        ],
        domains: [
            "finom.co",
            "finom.com",
            "qonto.com",
            "kontist.com",
            "sparkasse.de",
            "finanzfluss.de",
            "finanzguru.de",
            "paypal.com",
            "n26.com",
            "dkb.de",
            "ing.de",
            "comdirect.de",
            "commerzbank.de",
            "deutsche-bank.de",
            "consorsbank.de",
            "revolut.com",
            "trade-republic.com",
            "traderepublic.com",
            "1password.com",
            "bitwarden.com",
            "accounts.google.com",
            "appleid.apple.com",
        ] + revisionAdditions.flatMap(\.zones.domains),
        domainKeywords: ["sparkasse", "haspa", "ksk", "spk"]
    )

    // MARK: Default revisions

    /// Revision of ``defaults``. Stored settings remember the revision they were last migrated to
    /// (`TrackerSettings.privacyZonesRevision`); entries added in later revisions are merged in once on load,
    /// so an entry the user removed afterwards stays removed.
    public static let defaultsRevision = 2

    /// Entries that were added to ``defaults`` after revision 1 (``defaults`` already contains them).
    static let revisionAdditions: [(revision: Int, zones: PrivacyZones)] = [
        (2, PrivacyZones(
            bundleIDs: [],
            appNames: [],
            domains: ["passwords.google.com", "chrome://password-manager", "chrome://settings"]
        )),
    ]

    /// Adds the default entries introduced after `revision` (duplicates are skipped). `domainKeywords` is a
    /// field of its own: stored zones without it get the default keywords from the decoder, so it is not
    /// touched here.
    public mutating func addDefaultEntries(after revision: Int) {
        for addition in Self.revisionAdditions where addition.revision > revision {
            Self.union(&bundleIDs, addition.zones.bundleIDs)
            Self.union(&appNames, addition.zones.appNames)
            Self.union(&domains, addition.zones.domains)
        }
    }

    private static func union(_ list: inout [String], _ additions: [String]) {
        for value in additions where !list.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) {
            list.append(value)
        }
    }

    // MARK: Matching

    /// True if the app itself is a privacy zone.
    public func containsApp(bundleID: String, appName: String) -> Bool {
        if bundleIDs.contains(where: { $0.caseInsensitiveCompare(bundleID) == .orderedSame }) { return true }
        return appNames.contains(where: { $0.caseInsensitiveCompare(appName) == .orderedSame })
    }

    /// True if the host equals a zone domain, is a subdomain of it, or contains a zone keyword.
    public func containsHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        let matchesDomain = domains.contains { entry in
            guard let zone = Self.zoneHost(entry) else { return false }
            return host == zone || host.hasSuffix("." + zone)
        }
        return matchesDomain || matchesKeyword(host)
    }

    /// The host part of a zone entry: "sparkasse.de" → "sparkasse.de", "chrome://settings" → "settings".
    static func zoneHost(_ entry: String) -> String? {
        let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.contains("://") else { return trimmed }
        return host(of: trimmed)
    }

    private func matchesKeyword(_ host: String) -> Bool {
        let keywords = domainKeywords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !keywords.isEmpty else { return false }
        let parts = host.split(whereSeparator: { $0 == "." || $0 == "-" }).map(String.init)
        return keywords.contains { keyword in
            parts.contains { keyword.count >= 5 ? $0.contains(keyword) : $0 == keyword }
        }
    }

    /// Host from a URL string without keeping the rest of the URL.
    public static func host(of urlString: String?) -> String? {
        guard let urlString, let host = URLComponents(string: urlString)?.host, !host.isEmpty else { return nil }
        let lower = host.lowercased()
        return lower.hasPrefix("www.") ? String(lower.dropFirst(4)) : lower
    }

    /// Single entry point used by every module before reading content.
    public func isPrivacyZone(_ window: WindowSnapshot) -> Bool {
        containsApp(bundleID: window.bundleID, appName: window.appName)
            || containsHost(Self.host(of: window.url))
    }

    // MARK: Codable (missing keys fall back to the defaults, so a newer field never breaks old settings)

    private enum CodingKeys: String, CodingKey {
        case bundleIDs, appNames, domains, domainKeywords
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self.defaults
        bundleIDs = try container.decodeIfPresent([String].self, forKey: .bundleIDs) ?? defaults.bundleIDs
        appNames = try container.decodeIfPresent([String].self, forKey: .appNames) ?? defaults.appNames
        domains = try container.decodeIfPresent([String].self, forKey: .domains) ?? defaults.domains
        domainKeywords = try container.decodeIfPresent([String].self, forKey: .domainKeywords) ?? defaults.domainKeywords
    }
}

/// Gate for anything that reads screen *content* (OCR, LLM with title, 24 h details).
public enum ContentAccessPolicy {
    /// OCR is allowed only if nothing sensitive could be on screen.
    public static func mayCaptureScreen(window: WindowSnapshot?, system: SystemSnapshot, settings: TrackerSettings) -> Bool {
        guard settings.ocrEnabled, let window else { return false }
        if system.screenLocked || system.secureInputActive { return false }
        if window.focusedElementIsSecure { return false }
        return mayReadDetails(window: window, settings: settings)
    }

    /// Titles/URLs may be handed to the local LLM and stored as 24 h detail. Never for privacy zones,
    /// private windows, windows whose content was withheld (fail closed: browser URL unreadable, private
    /// window not ruled out, title names a privacy-zone site) or is still being fetched.
    public static func mayReadDetails(window: WindowSnapshot, settings: TrackerSettings) -> Bool {
        !window.isPrivateWindow
            && !window.contentWithheld
            && !window.contentPending
            && !settings.privacyZones.isPrivacyZone(window)
    }
}
