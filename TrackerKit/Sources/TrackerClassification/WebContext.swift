import Foundation

/// Reads search queries and Google account hints from a parsed browser URL.
enum WebContext {
    /// Maximum length of an extracted search query.
    static let maxQueryLength = 200

    /// Search query on a known search engine, or nil.
    static func searchQuery(in url: ParsedURL, domain: String) -> String? {
        guard let parameters = searchParameters(host: url.host, domain: domain, path: url.path.lowercased()),
              let raw = url.queryValue(parameters)
        else { return nil }
        let query = TitleParser.collapseWhitespace(raw)
        return query.isEmpty ? nil : String(query.prefix(maxQueryLength))
    }

    /// Query parameter names used by the search engine at this host/path, nil if it is no search page.
    static func searchParameters(host: String, domain: String, path: String) -> [String]? {
        if isGoogleDomain(domain), host == domain, path.hasPrefix("/search") { return ["q"] }
        switch domain {
        case "bing.com" where path.hasPrefix("/search"): return ["q"]
        case "duckduckgo.com": return ["q"]
        case "ecosia.org" where path.hasPrefix("/search"): return ["q"]
        case "perplexity.ai" where path.hasPrefix("/search"): return ["q"]
        case "startpage.com": return ["query", "q"]
        default: break
        }
        if host == "search.brave.com", path.hasPrefix("/search") { return ["q"] }
        if host == "search.yahoo.com", path.hasPrefix("/search") { return ["p", "q"] }
        return nil
    }

    /// Google multi-login index from "/u/N/" in the path or "authuser=N".
    static func accountIndex(in url: ParsedURL) -> Int? {
        let segments = url.path.split(separator: "/")
        if let marker = segments.firstIndex(of: "u"), marker + 1 < segments.endIndex,
           let index = Int(segments[marker + 1]), index >= 0 {
            return index
        }
        if let value = url.queryValue(["authuser"]), let index = Int(value), index >= 0 {
            return index
        }
        return nil
    }

    /// "authuser=name@example.com" names the account directly.
    static func accountEmail(in url: ParsedURL) -> String? {
        url.queryValue(["authuser"]).flatMap(TitleParser.firstEmail(in:))
    }

    /// "google.com", "google.de", "google.co.uk" …
    static func isGoogleDomain(_ domain: String?) -> Bool {
        guard let domain else { return false }
        return domain.hasPrefix("google.")
    }
}
