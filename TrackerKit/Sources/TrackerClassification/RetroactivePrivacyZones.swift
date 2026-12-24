import Foundation
import TrackerCore

/// Applies privacy zones to segments that were recorded before the zone existed (the user adds a bank in the
/// settings after seeing its page title under "Review"): they get the fixed zone classification, which also makes
/// storage delete their 24 h detail (title, URL, topic).
public enum RetroactivePrivacyZones {
    /// The zone classification for one recorded segment.
    public struct Reclassification: Sendable, Equatable {
        public var segmentID: Int64
        public var classification: Classification

        public init(segmentID: Int64, classification: Classification) {
            self.segmentID = segmentID
            self.classification = classification
        }
    }

    /// True if `new` has an entry (bundle ID, app name, domain or keyword) that `old` does not have. Only then
    /// can recorded data newly fall into a zone; removing entries never needs a scrub.
    public static func gainedEntries(from old: PrivacyZones, to new: PrivacyZones) -> Bool {
        func added(_ old: [String], _ new: [String]) -> Bool {
            let known = Set(old.map(normalized))
            return new.map(normalized).contains { !$0.isEmpty && !known.contains($0) }
        }
        return added(old.bundleIDs, new.bundleIDs)
            || added(old.appNames, new.appNames)
            || added(old.domains, new.domains)
            || added(old.domainKeywords, new.domainKeywords)
    }

    /// Segments (read with their details) that `zones` covers but that are not marked as privacy zone yet,
    /// with the zone classification to store. Matches the app (bundle ID or name), the stored domain and the
    /// host of the detail URL (a zone may be a subdomain of the stored registrable domain).
    public static func reclassifications(of segments: [ActivitySegment], zones: PrivacyZones) -> [Reclassification] {
        segments.compactMap { segment in
            guard let id = segment.id, !segment.classification.isPrivacyZone else { return nil }
            let detailHost = PrivacyZones.host(of: segment.detail?.url)
            guard zones.containsApp(bundleID: segment.bundleID, appName: segment.appName)
                || zones.containsHost(segment.domain)
                || zones.containsHost(detailHost)
            else { return nil }
            let kind = PrivacyZoneKind(bundleID: segment.bundleID, appName: segment.appName, host: detailHost ?? segment.domain)
            return Reclassification(segmentID: id, classification: kind.classification)
        }
    }

    /// True if the context described by `features` lies in `zones` (app, host or registrable domain).
    public static func contains(_ features: ContextFeatures, zones: PrivacyZones) -> Bool {
        zones.containsApp(bundleID: features.bundleID, appName: features.appName)
            || zones.containsHost(features.host)
            || zones.containsHost(features.domain)
    }

    private static func normalized(_ entry: String) -> String {
        entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
