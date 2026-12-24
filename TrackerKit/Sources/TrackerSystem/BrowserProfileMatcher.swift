import Foundation

/// What the toolbar of a browser window says about private browsing.
enum PrivateWindowIndicator: Sendable, Equatable {
    /// No private-browsing label was found.
    case none
    /// An unambiguous private-browsing label ("Inkognito", "Privates Surfen", "Private Browsing" …).
    case privateWindow
    /// A label that reads exactly "Privat" / "Private": the private-browsing badge looks like this, but a
    /// profile can carry the same name, so the two cannot be told apart. Treated as "unknown" (fail closed).
    case ambiguous
}

/// Result of one search through a browser window's toolbar labels. Raw labels never leave the worker.
struct ToolbarProbeResult: Sendable, Equatable {
    /// Configured profile name found in the toolbar.
    var profileName: String?
    var indicator: PrivateWindowIndicator

    /// Nothing usable was found (the search is retried later).
    var isEmpty: Bool { profileName == nil && indicator == .none }
}

/// Finds the configured browser profile name in the labels of a browser toolbar.
enum BrowserProfileMatcher {
    /// Labels longer than this are page content or tooltips, not a profile button.
    static let maxLabelLength = 60

    /// Parts of toolbar labels that only a private / incognito window shows (lower-cased).
    /// Not verified on every browser version; a false positive only makes the tracker read less.
    static let privateWindowPhrases = [
        "inkognito", "incognito", "privates surfen", "privat surfen", "private browsing", "privates fenster",
        "private window", "privater modus", "private mode",
    ]
    /// Labels that may be the private-browsing badge *or* a profile name (lower-cased, whole label).
    static let ambiguousPrivateLabels: Set<String> = ["privat", "private"]

    /// Profile name and private-browsing indicator from the toolbar labels of one window.
    /// Labels that name private browsing are never used as a profile name ("Privates Surfen" ≠ profile "Privat").
    static func probe(labels: [String], profileNames: [String]) -> ToolbarProbeResult {
        var indicator = PrivateWindowIndicator.none
        var profileLabels: [String] = []
        for label in labels {
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= maxLabelLength else { continue }
            let lower = trimmed.lowercased()
            if privateWindowPhrases.contains(where: { lower.contains($0) }) {
                indicator = .privateWindow
                continue
            }
            if ambiguousPrivateLabels.contains(lower), indicator == .none {
                indicator = .ambiguous
            }
            profileLabels.append(trimmed)
        }
        return ToolbarProbeResult(profileName: match(labels: profileLabels, profileNames: profileNames), indicator: indicator)
    }

    /// Returns the configured profile name (canonical spelling from the settings) that best matches
    /// one of the toolbar labels, or nil. Case-insensitive "contains"; an exact label match beats a
    /// partial one, a longer configured name beats a shorter one, earlier labels win ties.
    static func match(labels: [String], profileNames: [String]) -> String? {
        let names = profileNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !names.isEmpty else { return nil }

        var best: (name: String, score: Int)?
        for label in labels {
            let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty, label.count <= maxLabelLength else { continue }
            for name in names {
                let score: Int
                if label.caseInsensitiveCompare(name) == .orderedSame {
                    score = 1_000 + name.count
                } else if label.range(of: name, options: .caseInsensitive) != nil {
                    score = name.count
                } else {
                    continue
                }
                if score > (best?.score ?? 0) {
                    best = (name, score)
                }
            }
        }
        return best?.name
    }
}
