import Foundation
import TrackerCore

/// What kind of privacy zone a context is. Decides the fixed classification of stage a).
public enum PrivacyZoneKind: String, Sendable, Equatable, CaseIterable {
    /// Password manager, Keychain, account login pages → category system, scope unknown.
    case passwordManager
    /// Business bank (Finom, Qonto, Kontist) → finance, work, admin.
    case businessBank
    /// Private banking / investing (Sparkasse, Finanzfluss …) → finance, personal, admin.
    case personalFinance

    /// Determines the kind of a context that is known to be in a privacy zone.
    public init(bundleID: String, appName: String, host: String?) {
        let id = bundleID.lowercased()
        let name = appName.lowercased()
        let host = host?.lowercased()

        if Self.passwordManagerBundlePrefixes.contains(where: id.hasPrefix)
            || Self.passwordManagerAppNames.contains(name)
            || Self.matches(host: host, anyOf: Self.passwordManagerDomains) {
            self = .passwordManager
        } else if Self.businessBankNames.contains(where: name.contains)
            || Self.matches(host: host, anyOf: Self.businessBankDomains) {
            self = .businessBank
        } else {
            self = .personalFinance
        }
    }

    /// The fixed classification for this zone: no topic, no review, confidence 1.
    public var classification: Classification {
        switch self {
        case .passwordManager:
            Classification(categoryID: BuiltInCategory.system.id, scope: .unknown, activityType: .admin,
                           confidence: 1, source: .privacyZone, isPrivacyZone: true)
        case .businessBank:
            Classification(categoryID: BuiltInCategory.finance.id, scope: .work, organization: nil, activityType: .admin,
                           confidence: 1, source: .privacyZone, isPrivacyZone: true)
        case .personalFinance:
            Classification(categoryID: BuiltInCategory.finance.id, scope: .personal, activityType: .admin,
                           confidence: 1, source: .privacyZone, isPrivacyZone: true)
        }
    }

    // MARK: Catalog

    static let passwordManagerBundlePrefixes = [
        "com.apple.passwords", "com.apple.keychainaccess", "com.1password.", "com.agilebits.", "com.bitwarden.",
        "com.lastpass.", "com.dashlane.", "me.proton.pass", "org.keepassxc.",
    ]
    static let passwordManagerAppNames: Set<String> = [
        "passwörter", "passwords", "schlüsselbundverwaltung", "keychain access", "1password", "bitwarden",
        "lastpass", "dashlane", "keepassxc", "proton pass",
    ]
    /// Password managers and account login pages.
    static let passwordManagerDomains = [
        "1password.com", "bitwarden.com", "lastpass.com", "dashlane.com", "accounts.google.com",
        "appleid.apple.com", "account.apple.com",
    ]
    /// Banks for businesses only; their Safari web apps are matched by name.
    static let businessBankNames = ["finom", "qonto", "kontist"]
    static let businessBankDomains = ["finom.co", "finom.com", "qonto.com", "kontist.com"]

    private static func matches(host: String?, anyOf domains: [String]) -> Bool {
        guard let host else { return false }
        return domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}
