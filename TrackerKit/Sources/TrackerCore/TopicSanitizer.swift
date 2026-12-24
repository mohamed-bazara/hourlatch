import Foundation

/// Cleans a short topic ("Research: solar storage") before it leaves this module.
///
/// Removes e-mail addresses, URLs, phone numbers, IBAN-like strings and other long digit
/// sequences, collapses whitespace and caps the result at ``maxLength`` characters.
/// Every topic produced by the local LLM passes through here; ``persistent(_:)`` is what storage keeps forever.
public enum TopicSanitizer {
    /// Maximum length of a sanitized topic in characters.
    public static let maxLength = 60
    /// Maximum number of words of a topic that is stored permanently on a segment (docs/11-areas.md).
    public static let maxPersistentWords = 5

    /// The topic as stored permanently on a segment: sanitized and cut to ``maxPersistentWords`` words.
    /// `nil` if nothing meaningful is left.
    public static func persistent(_ topic: String?) -> String? {
        guard let clean = sanitize(topic) else { return nil }
        let words = clean.split(whereSeparator: \.isWhitespace)
        guard words.count > maxPersistentWords else { return clean }
        let cut = words.prefix(maxPersistentWords).joined(separator: " ").trimmingCharacters(in: edgeJunk)
        guard cut.contains(where: \.isLetter) else { return nil }
        return cut + "…"
    }

    /// Returns the cleaned topic, or `nil` if nothing meaningful is left.
    public static func sanitize(_ topic: String?) -> String? {
        guard let topic else { return nil }

        // Line breaks, tabs and other control characters become plain spaces first.
        var text = String(String.UnicodeScalarView(topic.unicodeScalars.map {
            CharacterSet.controlCharacters.contains($0) ? " " : $0
        }))

        for rule in rules {
            text = rule.apply(to: text)
        }

        text = collapseWhitespace(text)
        text = Rule.emptyBrackets.apply(to: text)
        text = collapseWhitespace(text).trimmingCharacters(in: edgeJunk)

        guard text.contains(where: \.isLetter) else { return nil }
        return cap(text)
    }

    // MARK: - Rules

    /// A pattern whose matches are replaced by a space, optionally only if they contain enough digits.
    private struct Rule {
        let regex: NSRegularExpression
        let minDigits: Int

        init(_ pattern: String, caseInsensitive: Bool = true, minDigits: Int = 0) {
            // Patterns are compile-time constants; a typo is a programming error.
            regex = try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
            self.minDigits = minDigits
        }

        func apply(to text: String) -> String {
            let ns = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { return text }
            let result = NSMutableString(string: ns)
            for match in matches.reversed() {
                if minDigits > 0 {
                    let digits = ns.substring(with: match.range).count(where: \.isNumber)
                    if digits < minDigits { continue }
                }
                result.replaceCharacters(in: match.range, with: " ")
            }
            return result as String
        }

        static let emptyBrackets = Rule(#"\(\s*\)|\[\s*\]|\{\s*\}|<\s*>"#)
    }

    /// Applied in this order.
    private static let rules: [Rule] = [
        // E-mail addresses.
        Rule(#"[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}"#),
        // URLs with a scheme, "www." hosts and "domain.tld/path" forms.
        Rule(#"\b[A-Z][A-Z0-9+.\-]*://\S*"#),
        Rule(#"\bwww\.\S+"#),
        Rule(#"\b[A-Z0-9\-]+(?:\.[A-Z0-9\-]+)*\.[A-Z]{2,}/\S*"#),
        // IBAN-like: country code, check digits, groups of 4 (DE89 3704 0044 0532 0130 00).
        Rule(#"\b[A-Z]{2}\d{2}(?: ?[A-Z0-9]{4}){2,7}(?: ?[A-Z0-9]{1,4})?\b"#, caseInsensitive: false, minDigits: 8),
        // International phone numbers: +49 170 1234567, 0049 (0)30 123456.
        Rule(#"(?:\+|\b00)\d{1,3}(?:[\s\-/().]*\d){5,14}"#, minDigits: 6),
        // National phone numbers: 030 1234567, 0171-123 45 67, 089/12345.
        Rule(#"\b0\d{2,5}(?:[\s\-/]+\d{2,}){1,4}\b"#, minDigits: 6),
        // Grouped digit sequences (card, account or customer numbers): 4111 1111 1111 1111.
        Rule(#"\b\d{2,}(?:[ \-/]\d{2,}){2,}\b"#, minDigits: 8),
        // Any other long digit sequence.
        Rule(#"\d{5,}"#),
    ]

    /// Characters stripped from both ends after removal (dangling separators and quotes).
    private static let edgeJunk = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "-–—:|·•,;/\\\"'„“”‚‘’«»"))

    // MARK: - Helpers

    private static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Cuts at a word boundary if possible and marks the cut with "…".
    private static func cap(_ text: String) -> String {
        guard text.count > maxLength else { return text }
        let prefix = String(text.prefix(maxLength - 1)) // room for "…"
        if let lastSpace = prefix.lastIndex(of: " "),
           prefix.distance(from: prefix.startIndex, to: lastSpace) >= maxLength / 2 {
            return prefix[..<lastSpace].trimmingCharacters(in: edgeJunk) + "…"
        }
        return prefix.trimmingCharacters(in: .whitespaces) + "…"
    }
}
