import Foundation

/// How the tracker learns the URL shown by an app.
enum BrowserKind: Sendable, Equatable {
    /// Safari: AppleScript (Automation permission), Accessibility web area as fallback.
    case safari
    /// Google Chrome: AppleScript (Automation permission), Accessibility web area as fallback.
    case chrome
    /// Single-site web apps without AppleScript (Orbit, Safari web apps): Accessibility web area only.
    case webContentApp
    /// Any other browser: Accessibility web area (best effort).
    case otherBrowser

    /// The URL comes from AppleScript first.
    var isScriptable: Bool { self == .safari || self == .chrome }

    /// The toolbar may show a profile name worth searching for.
    var mayShowProfile: Bool { self != .webContentApp }
}

/// Known browser and web-content bundle IDs.
enum BrowserCatalog {
    static let safari = "com.apple.Safari"
    static let chrome = "com.google.Chrome"
    static let orbit = "com.dearnode.orbit"
    /// Safari web apps ("Add to Dock") get `com.apple.Safari.WebApp.<UUID>`.
    static let safariWebAppPrefix = "com.apple.safari.webapp."

    /// Lower-cased bundle IDs of other browsers (URL via Accessibility only).
    static let otherBrowsers: Set<String> = [
        "com.apple.safaritechnologypreview",
        "com.google.chrome.beta",
        "com.google.chrome.dev",
        "com.google.chrome.canary",
        "org.chromium.chromium",
        "com.brave.browser",
        "com.microsoft.edgemac",
        "company.thebrowser.browser",
        "company.thebrowser.dia",
        "com.vivaldi.vivaldi",
        "com.operasoftware.opera",
        "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
        "app.zen-browser.zen",
        "com.kagi.kagimacos",
    ]

    /// Classifies an app by bundle ID (case-insensitive). nil = not a browser / web app.
    static func kind(forBundleID bundleID: String) -> BrowserKind? {
        let lower = bundleID.lowercased()
        if lower == safari.lowercased() { return .safari }
        if lower == chrome.lowercased() { return .chrome }
        if lower == orbit || lower.hasPrefix(safariWebAppPrefix) { return .webContentApp }
        if otherBrowsers.contains(lower) { return .otherBrowser }
        return nil
    }
}
