import Foundation
import TrackerCore

/// Small least-recently-used cache in front of ``FeatureExtractor/features(for:)``.
///
/// The recording engine samples every few seconds, mostly with an unchanged window. Feature extraction
/// walks up the document path looking for ".git" (up to 12 file-existence checks), so its result is cached
/// per window content. The key holds raw titles/URLs, so the cache is RAM only: clear it when the screen
/// locks, and create a new one (or call ``removeAll()``) whenever settings or projects change, because
/// the extractor's output depends on them.
public struct FeatureCache: Sendable {
    /// Everything of a `WindowSnapshot` that `FeatureExtractor` reads.
    public struct Key: Sendable, Hashable {
        public var bundleID: String
        public var appName: String
        public var windowTitle: String?
        public var tabTitle: String?
        public var url: String?
        public var documentPath: String?
        public var browserProfile: String?
        public var isPrivateWindow: Bool
        public var contentWithheld: Bool

        public init(_ window: WindowSnapshot) {
            bundleID = window.bundleID
            appName = window.appName
            windowTitle = window.windowTitle
            tabTitle = window.tabTitle
            url = window.url
            documentPath = window.documentPath
            browserProfile = window.browserProfile
            isPrivateWindow = window.isPrivateWindow
            contentWithheld = window.contentWithheld
        }
    }

    private struct Entry: Sendable {
        var features: ContextFeatures
        var lastUse: UInt64
    }

    /// Maximum number of cached windows (at least 1).
    public let capacity: Int
    private var entries: [Key: Entry] = [:]
    private var useCounter: UInt64 = 0

    public init(capacity: Int = 64) {
        self.capacity = max(1, capacity)
    }

    /// Number of cached windows.
    public var count: Int { entries.count }

    /// Cached features for `window`, or the result of `extract` (which is then cached).
    public mutating func features(
        for window: WindowSnapshot,
        extract: (WindowSnapshot) -> ContextFeatures
    ) -> ContextFeatures {
        useCounter &+= 1
        let key = Key(window)
        if var entry = entries[key] {
            entry.lastUse = useCounter
            entries[key] = entry
            return entry.features
        }
        let features = extract(window)
        entries[key] = Entry(features: features, lastUse: useCounter)
        if entries.count > capacity, let oldest = entries.min(by: { $0.value.lastUse < $1.value.lastUse })?.key {
            entries.removeValue(forKey: oldest)
        }
        return features
    }

    /// Drops every cached entry (e.g. on screen lock or after a settings change).
    public mutating func removeAll() {
        entries.removeAll()
    }
}
