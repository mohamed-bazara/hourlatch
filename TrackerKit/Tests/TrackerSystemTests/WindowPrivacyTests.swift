import Foundation
import Testing
import TrackerCore
@testable import TrackerSystem

@Suite("AXDocument decoding")
struct DocumentPathTests {
    @Test("Percent-encoded spaces and umlauts are decoded")
    func spacesAndUmlauts() {
        let raw = "file:///Users/alex/Documents/Client%20A/Proposal%20M%C3%BCller.docx"
        #expect(WindowPrivacy.documentPath(fromAXDocument: raw) == "/Users/alex/Documents/Client A/Proposal Müller.docx")
    }

    @Test("Decomposed umlauts are normalised to NFC")
    func decomposedUmlauts() throws {
        // "U" + COMBINING DIAERESIS, as stored by some file systems.
        let raw = "file:///Users/m/U%CC%88bersicht%20%C3%84rzte/"
        let path = try #require(WindowPrivacy.documentPath(fromAXDocument: raw))
        #expect(path == "/Users/m/Übersicht Ärzte")
        #expect(path.unicodeScalars.count == "/Users/m/Übersicht Ärzte".precomposedStringWithCanonicalMapping.unicodeScalars.count)
    }

    @Test("Unencoded file URLs, localhost host, plain paths")
    func otherForms() {
        #expect(WindowPrivacy.documentPath(fromAXDocument: "file:///Users/m/Mein Ordner/Ä.txt") == "/Users/m/Mein Ordner/Ä.txt")
        #expect(WindowPrivacy.documentPath(fromAXDocument: "file://localhost/Users/m/a%20b.pages") == "/Users/m/a b.pages")
        #expect(WindowPrivacy.documentPath(fromAXDocument: "/Users/m/plain path/x.xlsx") == "/Users/m/plain path/x.xlsx")
        #expect(WindowPrivacy.documentPath(fromAXDocument: "file:///Users/m/projekt/") == "/Users/m/projekt")
    }

    @Test("Non-file values are rejected")
    func rejects() {
        #expect(WindowPrivacy.documentPath(fromAXDocument: "https://example.com/a.pdf") == nil)
        #expect(WindowPrivacy.documentPath(fromAXDocument: "") == nil)
        #expect(WindowPrivacy.documentPath(fromAXDocument: "   ") == nil)
        #expect(WindowPrivacy.documentPath(fromAXDocument: "Untitled") == nil)
    }
}

@Suite("Window privacy filter")
struct WindowPrivacyTests {
    let zones = PrivacyZones.defaults

    private func safari(url: String?, title: String? = "Kontostand – Sparkasse") -> WindowSnapshot {
        WindowSnapshot(
            bundleID: "com.apple.Safari", appName: "Safari", pid: 1,
            windowTitle: title, documentPath: nil, url: url, tabTitle: "Tab", browserProfile: "Agency"
        )
    }

    @Test("Privacy-zone host keeps only scheme and host")
    func zoneHost() {
        var snapshot = safari(url: "https://banking.sparkasse.de/konto?id=123#x")
        WindowPrivacy.apply(to: &snapshot, isPrivacyZoneApp: false, zones: zones, isWebContext: true, urlPending: false)
        #expect(snapshot.url == "https://banking.sparkasse.de")
        #expect(snapshot.windowTitle == nil)
        #expect(snapshot.tabTitle == nil)
        #expect(snapshot.documentPath == nil)
        #expect(snapshot.browserProfile == "Agency")
    }

    @Test("Privacy-zone app keeps only the host of its URL")
    func zoneApp() {
        var snapshot = WindowSnapshot(
            bundleID: "com.apple.Safari.WebApp.00000000-0000-4000-8000-000000000001", appName: "Finom", pid: 2,
            windowTitle: "Konto", url: "https://app.finom.co/accounts/42"
        )
        WindowPrivacy.apply(to: &snapshot, isPrivacyZoneApp: true, zones: zones, isWebContext: true, urlPending: false)
        #expect(snapshot.url == "https://app.finom.co")
        #expect(snapshot.windowTitle == nil)

        var native = WindowSnapshot(bundleID: "com.1password.1password", appName: "1Password", pid: 3, windowTitle: "Vault")
        WindowPrivacy.apply(to: &native, isPrivacyZoneApp: true, zones: zones, isWebContext: false, urlPending: false)
        #expect(native.windowTitle == nil)
        #expect(native.url == nil)
    }

    @Test("Title is withheld while the browser URL is pending")
    func pending() {
        var snapshot = safari(url: nil, title: "Some page")
        WindowPrivacy.apply(to: &snapshot, isPrivacyZoneApp: false, zones: zones, isWebContext: true, urlPending: true)
        #expect(snapshot.windowTitle == nil)
        #expect(snapshot.tabTitle == nil)
        #expect(snapshot.contentPending)

        // A resolved URL, a native app or a privacy-zone app is never flagged as pending.
        var resolved = safari(url: "https://example.com/a", title: "Some page")
        WindowPrivacy.apply(to: &resolved, isPrivacyZoneApp: false, zones: zones, isWebContext: true, urlPending: false)
        #expect(!resolved.contentPending)
        var native = WindowSnapshot(bundleID: "com.microsoft.VSCode", appName: "Code", pid: 4, windowTitle: "main.swift")
        WindowPrivacy.apply(to: &native, isPrivacyZoneApp: false, zones: zones, isWebContext: false, urlPending: true)
        #expect(!native.contentPending)
        var zoneApp = WindowSnapshot(bundleID: "com.1password.1password", appName: "1Password", pid: 3, windowTitle: "Vault")
        WindowPrivacy.apply(to: &zoneApp, isPrivacyZoneApp: true, zones: zones, isWebContext: true, urlPending: true)
        #expect(!zoneApp.contentPending)
    }

    @Test("Without a URL a browser window is withheld (fail closed), whatever its title")
    func noURLIsWithheld() {
        var paypal = safari(url: nil, title: "PayPal: Zusammenfassung")
        WindowPrivacy.apply(to: &paypal, isPrivacyZoneApp: false, zones: zones, isWebContext: true, urlPending: false)
        #expect(paypal.windowTitle == nil)
        #expect(paypal.contentWithheld)

        // dkb.de / ing.de can never be recognised from "Mein Banking | DKB" – so no title survives at all.
        var dkb = WindowSnapshot(bundleID: "com.google.Chrome", appName: "Google Chrome", pid: 9, windowTitle: "Mein Banking | DKB")
        WindowPrivacy.apply(
            to: &dkb, isPrivacyZoneApp: false, zones: zones, isWebContext: true, urlPending: false,
            privateWindow: WindowPrivacy.privateWindowEvidence(kind: .chrome, scriptTab: nil, toolbar: nil)
        )
        #expect(dkb.windowTitle == nil && dkb.tabTitle == nil && dkb.documentPath == nil)
        #expect(dkb.contentWithheld)
        #expect(!dkb.contentPending)
    }

    @Test("A Chrome window without URL gives no detail, no LLM request and no OCR")
    func chromeWithoutURLIsLockedDown() {
        var chrome = WindowSnapshot(bundleID: "com.google.Chrome", appName: "Google Chrome", pid: 9, windowTitle: "Umsätze – Sparkasse Musterstadt")
        WindowPrivacy.apply(
            to: &chrome, isPrivacyZoneApp: false, zones: zones, isWebContext: true, urlPending: false,
            privateWindow: WindowPrivacy.privateWindowEvidence(kind: .chrome, scriptTab: nil, toolbar: .done(.init(profileName: "Agency", indicator: .none)))
        )
        let settings = TrackerSettings()
        #expect(!ContentAccessPolicy.mayReadDetails(window: chrome, settings: settings))
        #expect(!ContentAccessPolicy.mayCaptureScreen(window: chrome, system: SystemSnapshot(), settings: settings))
    }

    @Test("A known URL whose title names a privacy-zone site is withheld and reduced to the host")
    func zoneTitleWithKnownURL() {
        var page = safari(url: "https://www.example-news.de/artikel/42?ref=x", title: "Sparkasse Musterstadt – Umsätze")
        page.tabTitle = nil
        WindowPrivacy.apply(to: &page, isPrivacyZoneApp: false, zones: zones, isWebContext: true, urlPending: false)
        #expect(page.windowTitle == nil)
        #expect(page.url == "https://example-news.de")
        #expect(page.contentWithheld)
    }

    @Test("Private, pending and unknown private-window status")
    func privateWindowEvidenceApplied() {
        var incognito = safari(url: "https://example.com/secret?q=1", title: "Secret")
        WindowPrivacy.apply(to: &incognito, isPrivacyZoneApp: false, zones: zones, isWebContext: true, urlPending: false, privateWindow: .knownPrivate)
        #expect(incognito.isPrivateWindow)
        #expect(incognito.url == "https://example.com")
        #expect(incognito.windowTitle == nil && incognito.tabTitle == nil)

        var pending = safari(url: "https://example.com/a", title: "Page")
        WindowPrivacy.apply(to: &pending, isPrivacyZoneApp: false, zones: zones, isWebContext: true, urlPending: false, privateWindow: .pending)
        #expect(pending.contentPending && !pending.contentWithheld)
        #expect(pending.windowTitle == nil)
        #expect(pending.url == "https://example.com")

        var unknown = safari(url: "https://example.com/a", title: "Page")
        WindowPrivacy.apply(to: &unknown, isPrivacyZoneApp: false, zones: zones, isWebContext: true, urlPending: false, privateWindow: .unknown)
        #expect(unknown.contentWithheld && !unknown.isPrivateWindow)
        #expect(unknown.windowTitle == nil)
        #expect(unknown.url == "https://example.com")
        #expect(unknown.browserProfile == "Agency")
    }

    @Test("Private-window evidence per browser")
    func privateWindowEvidence() {
        let normalTab = BrowserTabInfo(url: "https://a.de", title: "A", isPrivate: false)
        let incognitoTab = BrowserTabInfo(url: "https://a.de", title: "A", isPrivate: true)
        let agency = ToolbarProbe.done(.init(profileName: "Agency", indicator: .none))
        let ambiguous = ToolbarProbe.done(.init(profileName: "Privat", indicator: .ambiguous))
        let privateLabel = ToolbarProbe.done(.init(profileName: nil, indicator: .privateWindow))
        let nothing = ToolbarProbe.done(.init(profileName: nil, indicator: .none))

        // Chrome: the script's window mode decides; without it incognito cannot be ruled out.
        #expect(WindowPrivacy.privateWindowEvidence(kind: .chrome, scriptTab: normalTab, toolbar: agency) == .knownNormal)
        #expect(WindowPrivacy.privateWindowEvidence(kind: .chrome, scriptTab: incognitoTab, toolbar: agency) == .knownPrivate)
        #expect(WindowPrivacy.privateWindowEvidence(kind: .chrome, scriptTab: nil, toolbar: agency) == .unknown)
        #expect(WindowPrivacy.privateWindowEvidence(kind: .chrome, scriptTab: normalTab, toolbar: privateLabel) == .knownPrivate)

        // Safari: only a configured profile name without a private badge counts as a normal window.
        #expect(WindowPrivacy.privateWindowEvidence(kind: .safari, scriptTab: normalTab, toolbar: agency) == .knownNormal)
        #expect(WindowPrivacy.privateWindowEvidence(kind: .safari, scriptTab: normalTab, toolbar: privateLabel) == .knownPrivate)
        #expect(WindowPrivacy.privateWindowEvidence(kind: .safari, scriptTab: normalTab, toolbar: ambiguous) == .unknown)
        #expect(WindowPrivacy.privateWindowEvidence(kind: .safari, scriptTab: normalTab, toolbar: nothing) == .unknown)
        #expect(WindowPrivacy.privateWindowEvidence(kind: .safari, scriptTab: normalTab, toolbar: nil) == .unknown)
        #expect(WindowPrivacy.privateWindowEvidence(kind: .safari, scriptTab: nil, toolbar: .pending) == .pending)

        // Web apps have no private windows; other browsers cannot be checked.
        #expect(WindowPrivacy.privateWindowEvidence(kind: .webContentApp, scriptTab: nil, toolbar: nil) == .knownNormal)
        #expect(WindowPrivacy.privateWindowEvidence(kind: .otherBrowser, scriptTab: nil, toolbar: agency) == .unknown)
    }

    @Test("Normal pages and non-browser apps are untouched")
    func untouched() {
        var page = safari(url: "https://www.youtube.com/watch?v=1", title: "Video")
        WindowPrivacy.apply(to: &page, isPrivacyZoneApp: false, zones: zones, isWebContext: true, urlPending: false)
        #expect(page.url == "https://www.youtube.com/watch?v=1")
        #expect(page.windowTitle == "Video")

        var code = WindowSnapshot(bundleID: "com.microsoft.VSCode", appName: "Code", pid: 4, windowTitle: "PayPal integration – shop")
        WindowPrivacy.apply(to: &code, isPrivacyZoneApp: false, zones: zones, isWebContext: false, urlPending: true)
        #expect(code.windowTitle == "PayPal integration – shop")
    }

    @Test("Privacy-zone URLs are reduced before they are cached")
    func cacheSafe() {
        let bank = BrowserTabInfo(url: "https://banking.sparkasse.de/konto/4711", title: "Kontostand", isPrivate: false)
        #expect(WindowPrivacy.cacheSafe(bank, zones: zones) ==
            BrowserTabInfo(url: "https://banking.sparkasse.de", title: nil, isPrivate: false))
        let video = BrowserTabInfo(url: "https://youtube.com/watch?v=1", title: "Video", isPrivate: true)
        #expect(WindowPrivacy.cacheSafe(video, zones: zones) == video)
        #expect(WindowPrivacy.cacheSafeURL("https://www.paypal.com/myaccount/summary", zones: zones) == "https://paypal.com")
        #expect(WindowPrivacy.cacheSafeURL("https://example.com/a", zones: zones) == "https://example.com/a")
        #expect(WindowPrivacy.cacheSafeURL(nil, zones: zones) == nil)
    }

    @Test("Host-only URL and title heuristic helpers")
    func helpers() {
        #expect(WindowPrivacy.hostOnlyURL("http://localhost:3000/x?y=1") == "http://localhost")
        #expect(WindowPrivacy.hostOnlyURL("https://www.PayPal.com/myaccount") == "https://paypal.com")
        #expect(WindowPrivacy.hostOnlyURL("not a url") == nil)
        #expect(WindowPrivacy.titleMentionsPrivacyZone("Login – dkb.de", zones: zones))
        #expect(WindowPrivacy.titleMentionsPrivacyZone("Sparkasse Köln Bonn", zones: zones))
        #expect(!WindowPrivacy.titleMentionsPrivacyZone("Meeting with Ingrid", zones: zones))
        #expect(!WindowPrivacy.titleMentionsPrivacyZone("Google Docs", zones: zones))
        // Zone keywords: regional banks and their short forms.
        #expect(WindowPrivacy.titleMentionsPrivacyZone("Umsätze – Kreissparkasse Köln", zones: zones))
        #expect(WindowPrivacy.titleMentionsPrivacyZone("Haspa Online-Banking", zones: zones))
        #expect(WindowPrivacy.titleMentionsPrivacyZone("KSK Tübingen – Login", zones: zones))
        #expect(!WindowPrivacy.titleMentionsPrivacyZone("Taskboard – Sprint 4", zones: zones))
    }
}
