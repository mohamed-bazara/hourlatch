import Testing
import TrackerCore
@testable import TrackerIntelligence

@Suite("TopicSanitizer")
struct TopicSanitizerTests {
    @Test func keepsPlainTopic() {
        #expect(TopicSanitizer.sanitize("Research: solar storage") == "Research: solar storage")
        #expect(TopicSanitizer.sanitize("Planning 2026 (AI)") == "Planning 2026 (AI)")
    }

    @Test func nilAndEmpty() {
        #expect(TopicSanitizer.sanitize(nil) == nil)
        #expect(TopicSanitizer.sanitize("") == nil)
        #expect(TopicSanitizer.sanitize("   \n ") == nil)
    }

    @Test func removesEmailAddresses() {
        #expect(TopicSanitizer.sanitize("Mail an max.muster@example.com") == "Mail an")
        #expect(TopicSanitizer.sanitize("Reply from client <info@client-x.de> about proposal") == "Reply from client about proposal")
    }

    @Test func removesURLs() {
        #expect(TopicSanitizer.sanitize("Research https://example.com/a?b=c Speicher") == "Research Speicher")
        #expect(TopicSanitizer.sanitize("Lesen www.heise.de/news/123") == "Lesen")
        #expect(TopicSanitizer.sanitize("Doku developer.apple.com/documentation/vision") == "Doku")
    }

    @Test func removesPhoneNumbers() {
        #expect(TopicSanitizer.sanitize("Anruf +49 170 1234567") == "Anruf")
        #expect(TopicSanitizer.sanitize("Anruf (+49 170 1234567)") == "Anruf")
        #expect(TopicSanitizer.sanitize("Callback 030 1234567 Client") == "Callback Client")
        #expect(TopicSanitizer.sanitize("Hotline 0171-123 45 67") == "Hotline")
    }

    @Test func removesIBANsAndLongNumbers() {
        #expect(TopicSanitizer.sanitize("Transfer DE89 3704 0044 0532 0130 00") == "Transfer")
        #expect(TopicSanitizer.sanitize("Transfer DE89370400440532013000") == "Transfer")
        #expect(TopicSanitizer.sanitize("Bestellung 123456789 review") == "Bestellung review")
        #expect(TopicSanitizer.sanitize("Karte 4111 1111 1111 1111") == "Karte")
    }

    @Test func keepsShortNumbersAndUppercaseWords() {
        #expect(TopicSanitizer.sanitize("Sprint KW42 TEAM PLAN DEMO") == "Sprint KW42 TEAM PLAN DEMO")
        #expect(TopicSanitizer.sanitize("Bild 1600 px") == "Bild 1600 px")
    }

    @Test func onlySensitiveContentGivesNil() {
        #expect(TopicSanitizer.sanitize("max@example.com") == nil)
        #expect(TopicSanitizer.sanitize("+49 170 1234567") == nil)
    }

    @Test func collapsesWhitespaceAndQuotes() {
        #expect(TopicSanitizer.sanitize("  \"Code:\n\tLogin   page\"  ") == "Code: Login page")
    }

    @Test func capsLengthAtWordBoundary() throws {
        let long = "Research on very long topics about solar storage inverters and grid feed-in in detail"
        let result = try #require(TopicSanitizer.sanitize(long))
        #expect(result.count <= TopicSanitizer.maxLength)
        #expect(result.hasSuffix("…"))
        #expect(result.hasPrefix("Research on very long topics"))
        #expect(!result.dropLast().hasSuffix(" "))

        let noSpaces = String(repeating: "a", count: 100)
        #expect(TopicSanitizer.sanitize(noSpaces)?.count == TopicSanitizer.maxLength)
    }
}

@Suite("TopicSanitizer.persistent")
struct PersistentTopicTests {
    @Test func capsAtFiveWords() {
        #expect(TopicSanitizer.persistent("Research: solar storage") == "Research: solar storage")
        #expect(TopicSanitizer.persistent("one two three four five") == "one two three four five")
        #expect(TopicSanitizer.persistent("one two three four five six") == "one two three four five…")
    }

    @Test func removesPersonalData() {
        #expect(TopicSanitizer.persistent("Mail an max@example.com") == "Mail an")
        #expect(TopicSanitizer.persistent("Invoice 1234567") == "Invoice")
        #expect(TopicSanitizer.persistent("0171 1234567") == nil)
        #expect(TopicSanitizer.persistent(nil) == nil)
        #expect(TopicSanitizer.persistent("   ") == nil)
    }
}
