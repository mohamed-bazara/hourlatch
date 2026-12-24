import AppKit
import Foundation
import Testing
@testable import TrackerSystem

@Suite("Browser profile matching")
struct BrowserProfileMatcherTests {
    let names = ["Alex", "Persönlich", "Privat", "Personal", "Agency", "Products"]

    @Test("Case-insensitive contains returns the configured spelling")
    func contains() {
        #expect(BrowserProfileMatcher.match(labels: ["Profile: agency"], profileNames: names) == "Agency")
        #expect(BrowserProfileMatcher.match(labels: ["Back", "Forward", "PRODUCTS"], profileNames: names) == "Products")
        #expect(BrowserProfileMatcher.match(labels: ["persönlich"], profileNames: names) == "Persönlich")
    }

    @Test("Exact label beats partial, longer name beats shorter")
    func ranking() {
        #expect(BrowserProfileMatcher.match(labels: ["Privates Fenster", "Personal"], profileNames: names) == "Personal")
        #expect(BrowserProfileMatcher.match(labels: ["Finanzfluss Copilot"], profileNames: ["Finanzfluss", "Finanzfluss Copilot"]) == "Finanzfluss Copilot")
    }

    @Test("No match, empty names and long labels")
    func negatives() {
        #expect(BrowserProfileMatcher.match(labels: ["Back", "Reload"], profileNames: names) == nil)
        #expect(BrowserProfileMatcher.match(labels: ["Alex"], profileNames: ["", "  "]) == nil)
        let longLabel = "A very long page title that mentions Alex somewhere in the middle of it all"
        #expect(BrowserProfileMatcher.match(labels: [longLabel], profileNames: names) == nil)
    }

    @Test("Private-browsing labels are detected and never taken for a profile")
    func privateWindowLabels() {
        let safariPrivate = BrowserProfileMatcher.probe(labels: ["Back", "Privates Surfen"], profileNames: names)
        #expect(safariPrivate == ToolbarProbeResult(profileName: nil, indicator: .privateWindow))
        let english = BrowserProfileMatcher.probe(labels: ["Private Browsing"], profileNames: names)
        #expect(english.indicator == .privateWindow && english.profileName == nil)
        let chromeIncognito = BrowserProfileMatcher.probe(labels: ["Inkognito (2)"], profileNames: names)
        #expect(chromeIncognito.indicator == .privateWindow)
    }

    @Test("A label that reads exactly \"Privat\" is ambiguous (badge or profile)")
    func ambiguousLabel() {
        let probe = BrowserProfileMatcher.probe(labels: ["privat"], profileNames: names)
        #expect(probe == ToolbarProbeResult(profileName: "Privat", indicator: .ambiguous))
        #expect(BrowserProfileMatcher.probe(labels: ["Private"], profileNames: ["Agency"]).indicator == .ambiguous)
    }

    @Test("A normal profile label")
    func normalProfile() {
        let probe = BrowserProfileMatcher.probe(labels: ["Back", "Agency"], profileNames: names)
        #expect(probe == ToolbarProbeResult(profileName: "Agency", indicator: .none))
        #expect(BrowserProfileMatcher.probe(labels: ["Back"], profileNames: names).isEmpty)
        #expect(BrowserProfileMatcher.probe(labels: ["Back"], profileNames: []).isEmpty)
    }
}

@Suite("Browser catalog and AppleScript")
struct BrowserScriptTests {
    @Test("Bundle IDs map to URL sources")
    func catalog() {
        #expect(BrowserCatalog.kind(forBundleID: "com.apple.Safari") == .safari)
        #expect(BrowserCatalog.kind(forBundleID: "com.google.Chrome") == .chrome)
        #expect(BrowserCatalog.kind(forBundleID: "com.dearnode.orbit") == .webContentApp)
        #expect(BrowserCatalog.kind(forBundleID: "com.apple.Safari.WebApp.00000000-0000-4000-8000-000000000002") == .webContentApp)
        #expect(BrowserCatalog.kind(forBundleID: "org.mozilla.firefox") == .otherBrowser)
        #expect(BrowserCatalog.kind(forBundleID: "com.microsoft.VSCode") == nil)
        #expect(BrowserKind.safari.isScriptable && !BrowserKind.webContentApp.isScriptable)
        #expect(!BrowserKind.webContentApp.mayShowProfile && BrowserKind.chrome.mayShowProfile)
    }

    @Test("Scripts guard against launching the browser and hanging")
    func scripts() throws {
        let safari = try #require(BrowserScriptReader.scriptSource(for: "com.apple.Safari"))
        #expect(safari.contains("application id \"com.apple.Safari\" is running"))
        #expect(safari.contains("with timeout of 2 seconds"))
        let chrome = try #require(BrowserScriptReader.scriptSource(for: "com.google.Chrome"))
        #expect(chrome.contains("application id \"com.google.Chrome\" is running"))
        #expect(chrome.contains("mode of w"))
        #expect(BrowserScriptReader.scriptSource(for: "com.dearnode.orbit") == nil)
    }

    private func list(_ items: [String]) -> NSAppleEventDescriptor {
        let descriptor = NSAppleEventDescriptor.list()
        for (index, item) in items.enumerated() {
            descriptor.insert(NSAppleEventDescriptor(string: item), at: index + 1)
        }
        return descriptor
    }

    @Test("Script results are parsed, incognito detected")
    func parse() {
        #expect(BrowserScriptReader.parse(list(["https://a.example/x", "Title"])) ==
            .tab(BrowserTabInfo(url: "https://a.example/x", title: "Title", isPrivate: false)))
        #expect(BrowserScriptReader.parse(list(["https://b.example", "B", "incognito"])) ==
            .tab(BrowserTabInfo(url: "https://b.example", title: "B", isPrivate: true)))
        #expect(BrowserScriptReader.parse(list(["https://b.example", "", "normal"])) ==
            .tab(BrowserTabInfo(url: "https://b.example", title: nil, isPrivate: false)))
        #expect(BrowserScriptReader.parse(list([])) == .noWindow)
        #expect(BrowserScriptReader.parse(list(["", ""])) == .noWindow)
    }

    @Test("NSAppleScript compiles and runs on a background queue (local script, no Apple Events)")
    func offMainExecution() async {
        let outcome: BrowserScriptOutcome = await withCheckedContinuation { continuation in
            DispatchQueue(label: "TrackerSystemTests.applescript").async {
                guard let script = NSAppleScript(source: #"return {"https://x.example/", "X", "incognito"}"#) else {
                    continuation.resume(returning: .failed)
                    return
                }
                var error: NSDictionary?
                guard script.compileAndReturnError(&error) else {
                    continuation.resume(returning: .failed)
                    return
                }
                let result = script.executeAndReturnError(&error)
                continuation.resume(returning: error == nil ? BrowserScriptReader.parse(result) : .failed)
            }
        }
        #expect(outcome == .tab(BrowserTabInfo(url: "https://x.example/", title: "X", isPrivate: true)))
    }

    @Test("Results are tagged with the requested title unless the tab clearly changed")
    func titleKey() {
        #expect(BrowserScriptReader.titleKey(requestedTitle: "Inbox", reportedTitle: "Inbox") == "Inbox")
        #expect(BrowserScriptReader.titleKey(requestedTitle: "YouTube - Google Chrome", reportedTitle: "YouTube") == "YouTube - Google Chrome")
        #expect(BrowserScriptReader.titleKey(requestedTitle: "Inbox", reportedTitle: "Wikipedia") == "Wikipedia")
        #expect(BrowserScriptReader.titleKey(requestedTitle: nil, reportedTitle: "Wikipedia") == nil)
        #expect(BrowserScriptReader.titleKey(requestedTitle: "Inbox", reportedTitle: nil) == "Inbox")
    }
}
