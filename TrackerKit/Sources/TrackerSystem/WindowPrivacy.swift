import Foundation
import TrackerCore

/// Decoding of Accessibility values and the privacy filtering applied to every `WindowSnapshot`
/// before it leaves `SystemMonitor`. Pure functions, unit-tested.
enum WindowPrivacy {
    /// Converts an `AXDocument` value (usually a percent-encoded `file://` URL) into a POSIX path.
    /// Returns nil for non-file URLs. The result is NFC-normalised so that folder names compare
    /// equal regardless of how the file system stored umlauts.
    static func documentPath(fromAXDocument raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("/") {
            return normalizedPath(trimmed)
        }
        guard trimmed.lowercased().hasPrefix("file:") else { return nil }
        if let url = URL(string: trimmed), url.isFileURL {
            let path = url.path(percentEncoded: false)
            if !path.isEmpty { return normalizedPath(path) }
        }
        // Fallback: strip the scheme (and an optional "localhost" host) by hand.
        var rest = Substring(trimmed.dropFirst("file:".count))
        while rest.hasPrefix("//") { rest = rest.dropFirst(2) }
        if rest.lowercased().hasPrefix("localhost/") { rest = rest.dropFirst("localhost".count) }
        if !rest.hasPrefix("/") { rest = "/" + rest }
        guard let decoded = String(rest).removingPercentEncoding else { return nil }
        return normalizedPath(decoded)
    }

    private static func normalizedPath(_ path: String) -> String {
        var path = path.precomposedStringWithCanonicalMapping
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// Reduces a URL to "scheme://host" (no port, path, query or fragment).
    static func hostOnlyURL(_ urlString: String) -> String? {
        guard let host = PrivacyZones.host(of: urlString) else { return nil }
        let scheme = URLComponents(string: urlString)?.scheme?.lowercased() ?? "https"
        return "\(scheme)://\(host)"
    }

    /// URL as it may be kept in the RAM caches: privacy-zone hosts are reduced to "scheme://host".
    static func cacheSafeURL(_ urlString: String?, zones: PrivacyZones) -> String? {
        guard let urlString else { return nil }
        return zones.containsHost(PrivacyZones.host(of: urlString)) ? hostOnlyURL(urlString) : urlString
    }

    /// Tab as it may be kept in the RAM caches: on a privacy-zone host only "scheme://host" remains.
    static func cacheSafe(_ tab: BrowserTabInfo, zones: PrivacyZones) -> BrowserTabInfo {
        guard let url = tab.url, zones.containsHost(PrivacyZones.host(of: url)) else { return tab }
        return BrowserTabInfo(url: hostOnlyURL(url), title: nil, isPrivate: tab.isPrivate)
    }

    /// Does a page title name a privacy-zone site? Matches the full zone domain ("dkb.de"), for two-label
    /// zones the distinctive name ("Sparkasse", "PayPal") as a whole word, and the zone keywords
    /// ("Sparkasse Musterstadt", "Kreissparkasse"; short keywords such as "ksk" only as a whole word).
    /// Short names (< 5 letters) only match as full domain.
    static func titleMentionsPrivacyZone(_ title: String, zones: PrivacyZones) -> Bool {
        let lowerTitle = title.lowercased()
        let words = Set(lowerTitle.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" }).map(String.init))
        for domain in zones.domains {
            let zone = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !zone.isEmpty else { continue }
            if lowerTitle.contains(zone) { return true }
            let labels = zone.split(separator: ".")
            guard labels.count == 2, let name = labels.first, name.count >= 5 else { continue }
            if words.contains(String(name)) { return true }
        }
        let parts = lowerTitle.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        for keyword in zones.domainKeywords {
            let keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !keyword.isEmpty else { continue }
            if parts.contains(where: { keyword.count >= 5 ? $0.contains(keyword) : $0 == keyword }) { return true }
        }
        return false
    }

    /// Decides what is known about private browsing for a browser window (pure, unit-tested).
    /// - Parameters:
    ///   - kind: the browser kind of the frontmost app.
    ///   - scriptTab: the tab reported by AppleScript, nil when the URL did not come from the script.
    ///   - toolbar: the toolbar search for this window (nil: no window element, e.g. no Accessibility).
    static func privateWindowEvidence(kind: BrowserKind, scriptTab: BrowserTabInfo?, toolbar: ToolbarProbe?) -> PrivateWindowEvidence {
        if kind == .webContentApp { return .knownNormal }
        if case .done(let result)? = toolbar, result.indicator == .privateWindow { return .knownPrivate }
        switch kind {
        case .chrome:
            // Only Chrome's script reports the window mode; without it incognito cannot be ruled out.
            guard let scriptTab else { return .unknown }
            return scriptTab.isPrivate ? .knownPrivate : .knownNormal
        case .safari:
            // Safari offers no scripting property for private windows. A normal window is only assumed when
            // the toolbar shows a configured profile name and no (possible) private-browsing badge.
            switch toolbar {
            case .pending?:
                return .pending
            case .done(let result)?:
                return result.profileName != nil && result.indicator == .none ? .knownNormal : .unknown
            case nil:
                return .unknown
            }
        case .otherBrowser:
            return .unknown
        case .webContentApp:
            return .knownNormal
        }
    }

    /// Applies the privacy rules to a snapshot (fail closed for browsers and web apps):
    /// - privacy-zone app or privacy-zone host: only "scheme://host" survives, no title/path/tab title;
    /// - browser/web app whose URL (or private-window check) is still running: title, tab title and path are
    ///   withheld for this sample and `contentPending` is set, so a banking page title can never slip through
    ///   before its URL is known and consumers can tell this from "window without a URL";
    /// - private / incognito window: `isPrivateWindow`, only "scheme://host", no title/path;
    /// - browser/web app without a URL, with unknown private-window status, or whose title names a
    ///   privacy-zone site: `contentWithheld`, only "scheme://host", no title/path. Such a window never
    ///   gets details, LLM requests or OCR (`ContentAccessPolicy`).
    static func apply(
        to snapshot: inout WindowSnapshot,
        isPrivacyZoneApp: Bool,
        zones: PrivacyZones,
        isWebContext: Bool,
        urlPending: Bool,
        privateWindow: PrivateWindowEvidence = .knownNormal
    ) {
        if let url = snapshot.url, isPrivacyZoneApp || zones.containsHost(PrivacyZones.host(of: url)) {
            snapshot.url = hostOnlyURL(url)
            stripContent(&snapshot)
            return
        }
        if isPrivacyZoneApp {
            snapshot.url = nil
            stripContent(&snapshot)
            return
        }
        guard isWebContext else { return }
        if urlPending, snapshot.url == nil {
            stripContent(&snapshot)
            snapshot.contentPending = true
            return
        }
        switch privateWindow {
        case .knownPrivate:
            snapshot.isPrivateWindow = true
            reduceToHost(&snapshot)
            return
        case .pending:
            reduceToHost(&snapshot)
            snapshot.contentPending = true
            return
        case .unknown:
            reduceToHost(&snapshot)
            snapshot.contentWithheld = true
            return
        case .knownNormal:
            break
        }
        let namesZone = [snapshot.windowTitle, snapshot.tabTitle].contains { title in
            title.map { titleMentionsPrivacyZone($0, zones: zones) } ?? false
        }
        if snapshot.url == nil || namesZone {
            reduceToHost(&snapshot)
            snapshot.contentWithheld = true
        }
    }

    private static func reduceToHost(_ snapshot: inout WindowSnapshot) {
        snapshot.url = snapshot.url.flatMap(hostOnlyURL)
        stripContent(&snapshot)
    }

    private static func stripContent(_ snapshot: inout WindowSnapshot) {
        snapshot.windowTitle = nil
        snapshot.tabTitle = nil
        snapshot.documentPath = nil
    }
}

/// What is known about whether a browser window is a private / incognito window.
enum PrivateWindowEvidence: Sendable, Equatable {
    /// Not private: the browser said so (Chrome script), the toolbar shows a configured profile (Safari),
    /// or the app has no private windows (web apps).
    case knownNormal
    /// Private / incognito window (Chrome script mode or a private-browsing label in the toolbar).
    case knownPrivate
    /// The toolbar search for a new window is still running.
    case pending
    /// Cannot be ruled out (fail closed).
    case unknown
}
