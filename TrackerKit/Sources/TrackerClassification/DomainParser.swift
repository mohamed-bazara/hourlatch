import Foundation

/// Host / registrable-domain helpers. Pure string work, no lookups.
public enum DomainParser {
    /// Two-label public suffixes ("co.uk") and multi-tenant hosting suffixes ("github.io"),
    /// for which the registrable domain has three labels.
    static let multiPartSuffixes: Set<String> = [
        // Country second-level domains
        "co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk", "ltd.uk", "plc.uk", "net.uk", "nhs.uk", "sch.uk",
        "com.au", "net.au", "org.au", "edu.au", "gov.au", "asn.au", "id.au",
        "co.jp", "ne.jp", "or.jp", "ac.jp", "go.jp", "ad.jp", "ed.jp", "gr.jp", "lg.jp",
        "com.br", "net.br", "org.br", "gov.br", "edu.br",
        "co.nz", "org.nz", "net.nz", "govt.nz", "ac.nz",
        "co.za", "org.za", "gov.za", "ac.za",
        "co.in", "net.in", "org.in", "gov.in", "ac.in",
        "co.kr", "or.kr", "go.kr", "ac.kr",
        "co.il", "org.il", "gov.il", "ac.il",
        "co.at", "or.at", "gv.at", "ac.at",
        "com.mx", "com.tr", "com.cn", "com.hk", "com.sg", "com.ar", "com.tw", "com.my", "com.ph",
        "com.pl", "com.es", "com.pt", "com.ua", "com.eg", "com.sa", "com.co", "com.pe", "com.vn",
        "co.id", "co.th",
        // Multi-tenant hosting: every subdomain is a separate site
        "github.io", "gitlab.io", "herokuapp.com", "netlify.app", "vercel.app", "pages.dev", "web.app",
        "firebaseapp.com", "myshopify.com", "atlassian.net", "sharepoint.com", "zendesk.com", "notion.site",
        "webflow.io", "wixsite.com", "azurewebsites.net", "blogspot.com", "wordpress.com", "cloudfront.net",
        "onrender.com", "fly.dev", "supabase.co", "ngrok.io", "ngrok-free.app", "trycloudflare.com",
    ]

    /// Lowercased host of an http(s) URL, without "www." and without brackets / trailing dot.
    /// Returns nil for other schemes (about:, file:, chrome: …) and unparsable strings.
    public static func host(fromURL urlString: String) -> String? {
        ParsedURL(urlString)?.host
    }

    /// Normalizes a raw host: lowercased, no "www.", no IPv6 brackets, no trailing dot.
    public static func normalizeHost(_ raw: String) -> String? {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        while host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("www."), host.count > 4 { host = String(host.dropFirst(4)) }
        return host.isEmpty ? nil : host
    }

    /// Local development hosts: localhost, loopback, *.localhost / *.local / *.test and private IP ranges.
    public static func isLocalhost(_ host: String) -> Bool {
        let host = normalizeHost(host) ?? host
        if host == "localhost" || host == "0.0.0.0" { return true }
        if host.hasSuffix(".localhost") || host.hasSuffix(".local") || host.hasSuffix(".test") { return true }
        if let octets = ipv4Octets(host) {
            switch (octets[0], octets[1]) {
            case (127, _), (10, _), (192, 168), (0, 0): return true
            case (172, let second): return (16...31).contains(second)
            default: return false
            }
        }
        if host.contains(":") { // IPv6
            return host == "::1" || host == "0:0:0:0:0:0:0:1" || host.hasPrefix("fe80:") || host.hasPrefix("fd")
        }
        return false
    }

    /// Registrable domain ("mail.google.com" → "google.com", "shop.example.co.uk" → "example.co.uk").
    /// Local hosts map to "localhost"; IP addresses are returned unchanged.
    public static func registrableDomain(of rawHost: String) -> String {
        guard let host = normalizeHost(rawHost) else { return rawHost.lowercased() }
        if isLocalhost(host) { return "localhost" }
        if ipv4Octets(host) != nil || host.contains(":") { return host }
        let labels = host.split(separator: ".", omittingEmptySubsequences: true)
        guard labels.count > 2 else { return host }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        let keep = multiPartSuffixes.contains(lastTwo) ? 3 : 2
        return labels.suffix(keep).joined(separator: ".")
    }

    /// The four octets of a dotted IPv4 address, or nil.
    static func ipv4Octets(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy(\.isASCIIDigit), let value = Int(part), value <= 255 else {
                return nil
            }
            octets.append(value)
        }
        return octets
    }
}

/// The parts of a browser URL that feature extraction needs. Never stored.
struct ParsedURL {
    let host: String
    let path: String
    let queryItems: [URLQueryItem]

    init?(_ raw: String?) {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = Self.hasScheme(trimmed) ? trimmed : "http://" + trimmed
        guard var components = URLComponents(string: candidate, encodingInvalidCharacters: true),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let rawHost = components.host, let host = DomainParser.normalizeHost(rawHost)
        else { return nil }
        // "+" means space in form-encoded queries; decode it before reading the items.
        if let query = components.percentEncodedQuery, query.contains("+") {
            components.percentEncodedQuery = query.replacingOccurrences(of: "+", with: "%20")
        }
        self.host = host
        self.path = components.path
        self.queryItems = components.queryItems ?? []
    }

    /// First non-empty value of one of the given query parameters (case-insensitive names).
    func queryValue(_ names: [String]) -> String? {
        for name in names {
            if let value = queryItems.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?.value,
               !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value
            }
        }
        return nil
    }

    /// True if the string starts with a URL scheme ("https://", "about:"); "localhost:3000" has none.
    private static func hasScheme(_ string: String) -> Bool {
        if string.contains("://") { return true }
        guard let colon = string.firstIndex(of: ":") else { return false }
        let afterColon = string[string.index(after: colon)...].prefix { $0 != "/" }
        // "host:port" is not a scheme.
        return !(afterColon.isEmpty == false && afterColon.allSatisfy(\.isASCIIDigit))
    }
}

extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
