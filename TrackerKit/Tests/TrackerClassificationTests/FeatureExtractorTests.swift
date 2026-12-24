import Foundation
import Testing
import TrackerCore
@testable import TrackerClassification

@Suite("FeatureExtractor – project hints")
struct ProjectHintTests {
    struct EditorTitle: Sendable {
        let bundleID: String
        let app: String
        let title: String
    }

    static let editorTitleCases: [Case<EditorTitle, String?>] = [
        Case(EditorTitle(bundleID: Fixture.Bundle.vsCode, app: "Code", title: "main.swift — agency-web"), "agency-web", "file — folder"),
        Case(EditorTitle(bundleID: Fixture.Bundle.vsCode, app: "Code", title: "agency-web"), "agency-web", "folder only"),
        Case(EditorTitle(bundleID: Fixture.Bundle.vsCode, app: "Code", title: "● main.swift — agency-web"), "agency-web", "dirty marker"),
        Case(EditorTitle(bundleID: Fixture.Bundle.vsCode, app: "Code", title: "main.swift — agency-web [SSH: devbox]"), "agency-web", "SSH remote"),
        Case(EditorTitle(bundleID: Fixture.Bundle.vsCode, app: "Code", title: "Client Müller (Workspace)"), "Client Müller", "workspace"),
        Case(EditorTitle(bundleID: Fixture.Bundle.vsCode, app: "Code", title: "a.ts — Client Müller (Workspace) [SSH: box]"), "Client Müller", "workspace over SSH"),
        Case(EditorTitle(bundleID: Fixture.Bundle.vsCode, app: "Code", title: "main.swift — agency-web — Visual Studio Code"), "agency-web", "app name suffix"),
        Case(EditorTitle(bundleID: Fixture.Bundle.vsCode, app: "Code", title: "main.swift - acme - Visual Studio Code"), "acme", "hyphen separators"),
        Case(EditorTitle(bundleID: Fixture.Bundle.vsCode, app: "Code", title: "[Extension Development Host] main.swift — acme"), "acme", "extension host"),
        Case(EditorTitle(bundleID: Fixture.Bundle.vsCode, app: "Code", title: "README.md — client.com"), "client.com", "dotted folder"),
        Case(EditorTitle(bundleID: Fixture.Bundle.vsCode, app: "Code", title: "Welcome — agency-web"), "agency-web", "welcome tab"),
        Case(EditorTitle(bundleID: Fixture.Bundle.vsCode, app: "Code", title: "Welcome"), nil, "welcome without folder"),
        Case(EditorTitle(bundleID: Fixture.Bundle.vsCode, app: "Code", title: "Untitled-1"), nil, "untitled"),
        Case(EditorTitle(bundleID: Fixture.Bundle.vsCode, app: "Code", title: "main.swift"), nil, "loose file"),
        Case(EditorTitle(bundleID: Fixture.Bundle.vsCode, app: "Code", title: "main.swift — Developer"), nil, "generic folder"),
        Case(EditorTitle(bundleID: Fixture.Bundle.cursor, app: "Cursor", title: "index.ts — acme-shop"), "acme-shop", "Cursor"),
        Case(EditorTitle(bundleID: Fixture.Bundle.cursor, app: "Cursor", title: "index.ts — shop-app — Cursor"), "shop-app", "Cursor with app name"),
        Case(EditorTitle(bundleID: Fixture.Bundle.vsCodium, app: "VSCodium", title: "app.py — data-tool"), "data-tool", "VSCodium"),
        Case(EditorTitle(bundleID: Fixture.Bundle.zed, app: "Zed", title: "acme-api — src/main.rs"), "acme-api", "Zed puts the project first"),
    ]

    @Test("Editor window titles", arguments: editorTitleCases)
    func editorTitles(_ row: Case<EditorTitle, String?>) {
        let window = Fixture.window(row.input.bundleID, app: row.input.app, title: row.input.title)
        #expect(Fixture.extractor(projects: []).features(for: window).projectHint == row.expected)
    }

    static let terminalPaths: [Case<String, String?>] = [
        Case("/Users/test/dev/acme/src", "acme", "inside a Git repository"),
        Case("/Users/test/dev/scratch", "scratch", "cwd name without Git"),
        Case("~/dev/tool", "tool", "tilde expansion"),
        Case("file:///Users/test/dev/My%20Tool/", "My Tool", "file URL"),
        Case("/Users/test/Desktop", nil, "Desktop is generic"),
        Case("/Users/test/Downloads", nil, "Downloads is generic"),
        Case("/Users/test", nil, "home folder"),
        Case("/Users/test/Library/Mobile Documents/com~apple~CloudDocs", nil, "iCloud Drive"),
        Case("/Users/test/Documents/Agency/Client Müller/site", "Client Müller", "project root wins"),
        Case("/private/tmp/build", nil, "system folder"),
    ]

    @Test("Terminal working directory", arguments: terminalPaths)
    func terminal(_ row: Case<String, String?>) {
        let extractor = Fixture.extractor(gitRepositories: ["/Users/test/dev/acme"])
        for (bundleID, app) in [(Fixture.Bundle.terminal, "Terminal"), (Fixture.Bundle.iTerm, "iTerm2"),
                                (Fixture.Bundle.ghostty, "Ghostty"), (Fixture.Bundle.warp, "Warp")] {
            let window = Fixture.window(bundleID, app: app, title: "zsh", path: row.input)
            #expect(extractor.features(for: window).projectHint == row.expected, "\(app)")
        }
    }

    @Test("Terminal without cwd has no hint from its title")
    func terminalWithoutPath() {
        let window = Fixture.window(Fixture.Bundle.terminal, app: "Terminal", title: "acme — -zsh — 80×24")
        #expect(Fixture.extractor(projects: []).features(for: window).projectHint == nil)
    }

    static let documentPaths: [Case<String, String?>] = [
        Case("/Users/test/Documents/Agency/Client Müller/Proposale/2026/Proposal.docx", "Client Müller", "below project root"),
        Case("file:///Users/test/Documents/Agency/Client%20M%C3%BCller/Plan.docx", "Client Müller", "file URL below root"),
        Case("/Users/test/Documents/Agency/Proposal.docx", nil, "file directly in the root"),
        Case("/Users/test/code/acme-app/docs/plan.docx", "acme-app", "Git repository"),
        Case("/Users/test/Documents/notes/a.docx", nil, "Git root is a generic folder"),
        Case("/Users/test/Downloads/invoice.docx", nil, "Downloads"),
        Case("/Users/test/Archiv/2024/brief.docx", nil, "no root, no Git: no guess from parent folder"),
        Case("/Volumes/SSD/Projects/Client Nord/a.docx", "Client Nord", "Git repository on an external disk"),
    ]

    @Test("Document paths (Word)", arguments: documentPaths)
    func documents(_ row: Case<String, String?>) {
        let extractor = Fixture.extractor(
            projects: [],
            gitRepositories: ["/Users/test/code/acme-app", "/Users/test/Documents", "/Volumes/SSD/Projects/Client Nord"]
        )
        let window = Fixture.window(Fixture.Bundle.word, app: "Microsoft Word", title: "Document", path: row.input)
        #expect(extractor.features(for: window).projectHint == row.expected)
    }

    @Test("Finder folders below a project root")
    func finder() {
        let extractor = Fixture.extractor(projects: [])
        let inside = Fixture.window(Fixture.Bundle.finder, app: "Finder", title: "Client Müller", path: "/Users/test/Documents/Agency/Client Müller")
        let root = Fixture.window(Fixture.Bundle.finder, app: "Finder", title: "Agency", path: "/Users/test/Documents/Agency")
        #expect(extractor.features(for: inside).projectHint == "Client Müller")
        #expect(extractor.features(for: root).projectHint == nil)
    }

    @Test("Project root beats the editor title")
    func rootBeatsEditorTitle() {
        let window = Fixture.window(
            Fixture.Bundle.vsCode, app: "Code", title: "index.ts — website",
            path: "/Users/test/Documents/Agency/Client Müller/website/index.ts"
        )
        #expect(Fixture.extractor(projects: []).features(for: window).projectHint == "Client Müller")
    }

    @Test("Editor without a usable title falls back to the Git repository of the document")
    func editorFallsBackToGit() {
        let window = Fixture.window(Fixture.Bundle.vsCode, app: "Code", title: "Welcome", path: "/Users/test/dev/acme/Sources/a.swift")
        let extractor = Fixture.extractor(projects: [], gitRepositories: ["/Users/test/dev/acme"])
        #expect(extractor.features(for: window).projectHint == "acme")
    }

    @Test("The file system is not walked for system paths")
    func noWalkInSystemFolders() {
        let everything = FeatureExtractor(settings: TrackerSettings(), projects: [], fileExists: { _ in true }, homeDirectory: Fixture.home)
        let window = Fixture.window(Fixture.Bundle.preview, app: "Vorschau", title: "x", path: "/private/var/folders/x/report.pdf")
        #expect(everything.features(for: window).projectHint == nil)
        let library = Fixture.window(Fixture.Bundle.preview, app: "Vorschau", title: "x", path: "/Library/Fonts/a.pdf")
        #expect(everything.features(for: library).projectHint == nil)
    }

    static let knownProjectTitles: [Case<String, String?>] = [
        Case("Proposal Müller Bau - Google Docs", "Müller Bau", "project name"),
        Case("Proposal Muller Bau", "Müller Bau", "diacritic-insensitive"),
        Case("MBAU Planung", "Müller Bau", "keyword"),
        Case("Müllerbau Website", nil, "not a whole word"),
        Case("ab sofort verfügbar", nil, "keyword shorter than 3 characters"),
        Case("Deploy acme-shop", "Acme", "longest keyword"),
        Case("Altkunde Invoice", nil, "archived project"),
    ]

    @Test("Known project names and keywords in titles", arguments: knownProjectTitles)
    func knownProjects(_ row: Case<String, String?>) {
        let window = Fixture.chrome("https://docs.google.com/document/d/abc/edit", title: row.input)
        #expect(Fixture.extractor().features(for: window).projectHint == row.expected)
    }

    @Test("Folder hints win over known project keywords in the title")
    func folderBeatsKeyword() {
        let window = Fixture.window(Fixture.Bundle.vsCode, app: "Code", title: "Müller Bau.md — website")
        #expect(Fixture.extractor().features(for: window).projectHint == "website")
    }
}

@Suite("FeatureExtractor – web context")
struct WebFeatureTests {
    @Test("Gmail: account e-mail, /u/N/ index, host and domain, normalized title")
    func gmail() {
        let window = Fixture.chrome(
            "https://mail.google.com/mail/u/1/#inbox",
            title: "Posteingang (3) - fixture@products.com - Gmail",
            profile: "Products"
        )
        let features = Fixture.extractor().features(for: window)
        #expect(features.isBrowser)
        #expect(features.host == "mail.google.com")
        #expect(features.domain == "google.com")
        #expect(features.accountEmail == "fixture@products.com")
        #expect(features.accountIndex == 1)
        #expect(features.browserProfile == "Products")
        #expect(features.normalizedTitle == "Posteingang - fixture@products.com - Gmail")
        #expect(features.searchQuery == nil)
        #expect(!features.isLocalhost)
    }

    @Test("authuser parameter: index or e-mail")
    func authuser() {
        let extractor = Fixture.extractor()
        let byIndex = extractor.features(for: Fixture.chrome("https://docs.google.com/document/d/abc/edit?authuser=2", title: "Doc"))
        #expect(byIndex.accountIndex == 2)
        let byEmail = extractor.features(for: Fixture.chrome("https://calendar.google.com/calendar/r?authuser=Name@Example.com", title: "Calendar"))
        #expect(byEmail.accountEmail == "name@example.com")
        #expect(byEmail.accountIndex == nil)
    }

    @Test("Tab title is preferred over the window title")
    func tabTitle() {
        let window = Fixture.window(Fixture.Bundle.orbit, app: "Orbit", title: "Orbit", url: "https://mail.google.com/mail/u/0/",
                                    tab: "Inbox - privat@gmail.com - Gmail")
        let features = Fixture.extractor().features(for: window)
        #expect(features.accountEmail == "privat@gmail.com")
        #expect(features.normalizedTitle == "Inbox - privat@gmail.com - Gmail")
    }

    static let searches: [Case<String, String?>] = [
        Case("https://www.google.de/search?q=solar+speicher&hl=de", "solar speicher"),
        Case("https://www.google.com/search?q=c%2B%2B+templates", "c++ templates"),
        Case("https://www.google.co.uk/search?q=tea", "tea"),
        Case("https://www.bing.com/search?q=swift+concurrency", "swift concurrency"),
        Case("https://duckduckgo.com/?q=privacy+tools&ia=web", "privacy tools"),
        Case("https://www.ecosia.org/search?method=index&q=baum", "baum"),
        Case("https://search.brave.com/search?q=brave+test", "brave test"),
        Case("https://www.perplexity.ai/search?q=what+is+swift", "what is swift"),
        Case("https://search.yahoo.com/search?p=yahoo+query", "yahoo query"),
        Case("https://www.google.com/maps?q=berlin", nil),
        Case("https://example.com/search?q=shop", nil),
        Case("https://mail.google.com/mail/u/0/#search/foo", nil),
        Case("https://www.google.com/search?q=%20%20", nil),
    ]

    @Test("Search queries on known search engines", arguments: searches)
    func searchQuery(_ row: Case<String, String?>) {
        let features = Fixture.extractor().features(for: Fixture.chrome(row.input, title: "Suche"))
        #expect(features.searchQuery == row.expected)
    }

    struct HostDomain: Sendable, CustomStringConvertible {
        let host: String
        let domain: String
        var description: String { "\(host) → \(domain)" }
    }

    static let domains: [Case<String, HostDomain>] = [
        Case("https://www.Example.co.uk/a", HostDomain(host: "example.co.uk", domain: "example.co.uk")),
        Case("https://shop.example.co.uk/x", HostDomain(host: "shop.example.co.uk", domain: "example.co.uk")),
        Case("https://a.b.example.com/", HostDomain(host: "a.b.example.com", domain: "example.com")),
        Case("https://news.example.com.au", HostDomain(host: "news.example.com.au", domain: "example.com.au")),
        Case("https://www.service.gov.uk/x", HostDomain(host: "service.gov.uk", domain: "service.gov.uk")),
        Case("https://lib.ox.ac.uk", HostDomain(host: "lib.ox.ac.uk", domain: "ox.ac.uk")),
        Case("https://shop.rakuten.co.jp", HostDomain(host: "shop.rakuten.co.jp", domain: "rakuten.co.jp")),
        Case("https://loja.example.com.br", HostDomain(host: "loja.example.com.br", domain: "example.com.br")),
        Case("https://client.atlassian.net/jira", HostDomain(host: "client.atlassian.net", domain: "client.atlassian.net")),
        Case("https://mail.google.com/mail/u/0/", HostDomain(host: "mail.google.com", domain: "google.com")),
        Case("https://youtu.be/abc", HostDomain(host: "youtu.be", domain: "youtu.be")),
        Case("https://WWW.Example.org./path", HostDomain(host: "example.org", domain: "example.org")),
    ]

    @Test("Host and registrable domain", arguments: domains)
    func domain(_ row: Case<String, HostDomain>) {
        let features = Fixture.extractor().features(for: Fixture.safari(row.input))
        #expect(features.host == row.expected.host)
        #expect(features.domain == row.expected.domain)
    }

    static let localhosts: [Case<String, Bool>] = [
        Case("http://localhost:3000/", true),
        Case("http://127.0.0.1:8080", true),
        Case("http://[::1]:5173/", true),
        Case("http://0.0.0.0:8000", true),
        Case("http://app.localhost:3000", true),
        Case("http://myapp.local", true),
        Case("https://shop.test/admin", true),
        Case("http://192.168.1.20", true),
        Case("http://10.0.0.5:9000", true),
        Case("http://172.16.0.1", true),
        Case("http://172.31.255.1", true),
        Case("localhost:3000/dashboard", true),
        Case("http://172.32.0.1", false),
        Case("http://8.8.8.8", false),
        Case("https://localhost.example.com", false),
        Case("https://local.com", false),
    ]

    @Test("Localhost detection incl. private IP ranges", arguments: localhosts)
    func localhost(_ row: Case<String, Bool>) {
        let features = Fixture.extractor().features(for: Fixture.chrome(row.input))
        #expect(features.isLocalhost == row.expected)
        if row.expected {
            #expect(features.domain == "localhost")
        } else {
            #expect(features.domain != "localhost")
        }
    }

    @Test("Non-web URLs produce no host")
    func nonWebURLs() {
        let extractor = Fixture.extractor()
        for url in ["about:blank", "chrome://newtab/", "file:///Users/test/a.html", "favorites://", ""] {
            let features = extractor.features(for: Fixture.safari(url))
            #expect(features.host == nil, "\(url)")
            #expect(features.domain == nil, "\(url)")
        }
    }

    @Test("Browsers vs. other apps; Safari web apps are web contexts")
    func browsers() {
        let browsers = ["com.apple.Safari", "com.google.Chrome", "com.dearnode.orbit", "org.mozilla.firefox",
                        "company.thebrowser.Browser", "com.brave.Browser", "com.microsoft.edgemac"]
        for bundleID in browsers {
            #expect(Fixture.extractor().features(for: Fixture.window(bundleID, app: "B", url: "https://x.org")).isBrowser, "\(bundleID)")
        }
        #expect(!Fixture.extractor().features(for: Fixture.window(Fixture.Bundle.vsCode, app: "Code")).isBrowser)

        let webApp = Fixture.window("com.apple.Safari.WebApp.1234", app: "Dashboard", title: "Home", url: "https://app.example.com/dash")
        let features = Fixture.extractor().features(for: webApp)
        #expect(!features.isBrowser)
        #expect(features.domain == "example.com")
        #expect(AppCatalog.isWebApp(bundleID: "com.apple.Safari.WebApp.1234"))
    }
}

@Suite("FeatureExtractor – privacy")
struct FeaturePrivacyTests {
    @Test("Privacy zone (Sparkasse in Safari): only app and host/domain")
    func bankingSite() {
        let window = Fixture.safari(
            "https://www.sparkasse.de/banking?konto=123&q=geheim",
            title: "Konto 123 – max@example.com – Sparkasse",
            profile: "Alex"
        )
        let features = Fixture.extractor().features(for: window)
        #expect(features == ContextFeatures(
            bundleID: Fixture.Bundle.safari, appName: "Safari", isBrowser: true,
            host: "sparkasse.de", domain: "sparkasse.de"
        ))
    }

    @Test("Finom web app: nothing but app and domain")
    func finom() {
        let window = Fixture.window(Fixture.Bundle.finomWebApp, app: "Finom", title: "Finom – fixture@products.com",
                                    url: "https://app.finom.co/transactions?search=miete", path: "/Users/test/dev/acme/x")
        let features = Fixture.extractor(gitRepositories: ["/Users/test/dev/acme"]).features(for: window)
        #expect(features == ContextFeatures(
            bundleID: Fixture.Bundle.finomWebApp, appName: "Finom", isBrowser: false,
            host: "app.finom.co", domain: "finom.co"
        ))
    }

    @Test("Private browser window: no title, query, e-mail, hint or profile")
    func privateWindow() {
        let window = Fixture.window(Fixture.Bundle.chrome, app: "Google Chrome",
                                    title: "Müller Bau geheim - me@private.de - Google Suche",
                                    url: "https://www.google.com/search?q=geheime+suche&authuser=1", profile: "Alex", isPrivate: true)
        let features = Fixture.extractor().features(for: window)
        #expect(features.normalizedTitle == nil)
        #expect(features.searchQuery == nil)
        #expect(features.accountEmail == nil)
        #expect(features.accountIndex == nil)
        #expect(features.projectHint == nil)
        #expect(features.browserProfile == nil)
        #expect(features.domain == "google.com")
    }

    @Test("Password manager: no hint from its document path")
    func passwordManager() {
        let window = Fixture.window("com.1password.1password", app: "1Password", title: "Bank – Login",
                                    path: "/Users/test/Documents/Agency/Client Müller/vault")
        let features = Fixture.extractor().features(for: window)
        #expect(features.projectHint == nil)
        #expect(features.normalizedTitle == nil)
    }
}
