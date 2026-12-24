import Foundation
import Testing
@testable import TrackerClassification

@Suite("Title parsing")
struct TitleParserTests {
    struct RawTitle: Sendable, CustomStringConvertible {
        let title: String
        let app: String
        var description: String { title }
    }

    static let titles: [Case<RawTitle, String?>] = [
        Case(RawTitle(title: "(3) Inbox - Google Chrome", app: "Google Chrome"), "Inbox"),
        Case(RawTitle(title: "Video title - YouTube - Mozilla Firefox", app: "Firefox"), "Video title - YouTube"),
        Case(RawTitle(title: "Posteingang (12) - a@b.de - Gmail - Google Chrome - Alex", app: "Google Chrome"), "Posteingang - a@b.de - Gmail"),
        Case(RawTitle(title: "Apple — Safari", app: "Safari"), "Apple"),
        Case(RawTitle(title: "●  main.swift   — acme", app: "Code"), "main.swift — acme"),
        Case(RawTitle(title: "Report.docx — Edited", app: "Microsoft Word"), "Report.docx"),
        Case(RawTitle(title: "⠋ claude: refactor parser", app: "Terminal"), "claude: refactor parser"),
        Case(RawTitle(title: "✳ Fix tests", app: "Terminal"), "Fix tests"),
        Case(RawTitle(title: "(99+) Feed | LinkedIn", app: "Safari"), "Feed | LinkedIn"),
        Case(RawTitle(title: "Jahresplan (2026)", app: "Notes"), "Jahresplan (2026)"),
        Case(RawTitle(title: "Line\nbreak\ttab", app: "X"), "Line break tab"),
        Case(RawTitle(title: "Notes", app: "Notes"), "Notes"),
        Case(RawTitle(title: "   ", app: "Safari"), nil),
    ]

    @Test("Normalized titles", arguments: titles)
    func normalize(_ row: Case<RawTitle, String?>) {
        #expect(TitleParser.normalize(row.input.title, appName: row.input.app) == row.expected)
    }

    @Test("Normalized titles are capped at 200 characters")
    func maxLength() {
        let title = String(repeating: "a", count: 300)
        #expect(TitleParser.normalize(title, appName: "X")?.count == 200)
    }

    static let emails: [Case<String, String?>] = [
        Case("Posteingang (3) - name@gmail.com - Gmail", "name@gmail.com"),
        Case("Inbox - First.Last+tag@Sub.Example.co.uk - Mail", "first.last+tag@sub.example.co.uk"),
        Case("mail me: x@y.de.", "x@y.de"),
        Case("two: a@b.de and c@d.de", "a@b.de"),
        Case("foo@bar", nil),
        Case("@handle on X", nil),
        Case("a@b.c", nil),
        Case("no email here", nil),
    ]

    @Test("First e-mail address in a title", arguments: emails)
    func email(_ row: Case<String, String?>) {
        #expect(TitleParser.firstEmail(in: row.input) == row.expected)
    }
}

@Suite("Domain parsing")
struct DomainParserTests {
    @Test("Registrable domains and local hosts")
    func registrableDomains() {
        #expect(DomainParser.registrableDomain(of: "a.b.c.example.com") == "example.com")
        #expect(DomainParser.registrableDomain(of: "user.github.io") == "user.github.io")
        #expect(DomainParser.registrableDomain(of: "example.com") == "example.com")
        #expect(DomainParser.registrableDomain(of: "127.0.0.1") == "localhost")
        #expect(DomainParser.registrableDomain(of: "93.184.216.34") == "93.184.216.34")
        #expect(DomainParser.registrableDomain(of: "[::1]") == "localhost")
        #expect(DomainParser.host(fromURL: "https://www.Sparkasse.de/x") == "sparkasse.de")
        #expect(DomainParser.host(fromURL: "mailto:x@y.de") == nil)
    }

    @Test("IPv4 parsing rejects malformed addresses")
    func ipv4() {
        #expect(DomainParser.ipv4Octets("192.168.0.1") == [192, 168, 0, 1])
        #expect(DomainParser.ipv4Octets("256.1.1.1") == nil)
        #expect(DomainParser.ipv4Octets("1.2.3") == nil)
        #expect(DomainParser.ipv4Octets("a.b.c.d") == nil)
    }
}
