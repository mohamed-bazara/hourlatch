import Foundation

/// Outcome of looking up the URL of the frontmost window.
enum URLResolution: Sendable, Equatable {
    /// Known (tab may be nil: no URL for this window).
    case resolved(BrowserTabInfo?)
    /// A background read for this window/title is running.
    case pending
    /// This source cannot deliver (no permission / script failed) – try the next source.
    case unavailable
}

/// State of the toolbar search (profile name, private-browsing label) for the frontmost window.
enum ToolbarProbe: Sendable, Equatable {
    /// The search for this window is still running.
    case pending
    case done(ToolbarProbeResult)

    var profileName: String? {
        if case .done(let result) = self { return result.profileName }
        return nil
    }
}

/// Caches of the slow readers, owned by `SystemMonitor` on the main actor.
/// Contains raw titles/URLs in RAM only; cleared on lock, sleep and `stop()`.
struct WindowCaches {
    struct ScriptEntry {
        var pid: pid_t
        /// Window title the result belongs to.
        var titleKey: String?
        var tab: BrowserTabInfo?
        var failed: Bool
        var fetchedAt: Date
    }

    struct WebAreaKey: Hashable, Sendable {
        var pid: pid_t
        var windowHash: Int
        var title: String?
    }

    struct WebAreaEntry {
        var url: String?
        var fetchedAt: Date
    }

    struct ProfileKey: Hashable, Sendable {
        var pid: pid_t
        var windowHash: Int
    }

    struct ProfileEntry {
        /// Configured profile name and private-browsing indicator found in the toolbar.
        var result: ToolbarProbeResult
        /// Profile names the search was done for (a settings change invalidates the entry).
        var profileNames: [String]
        var fetchedAt: Date
        var attempts: Int
    }

    static let maxWebAreaEntries = 32
    static let webAreaEntryLifetime: TimeInterval = 10 * 60
    static let maxProfileEntries = 128

    // AppleScript (per browser bundle ID)
    var scripts: [String: ScriptEntry] = [:]
    var scriptsInFlight: Set<String> = []
    var scriptPermissions: [String: PermissionStatus] = [:]
    var titleMismatchStreak: [String: Int] = [:]

    // Accessibility web area
    var webAreas: [WebAreaKey: WebAreaEntry] = [:]
    var webAreasInFlight: Set<WebAreaKey> = []

    // Browser profile (per window)
    var profiles: [ProfileKey: ProfileEntry] = [:]
    var profilesInFlight: Set<ProfileKey> = []

    // Apps that did not answer AX requests in time.
    var unresponsiveUntil: [pid_t: Date] = [:]

    /// Removes everything that belongs to a terminated process.
    mutating func evict(pid: pid_t) {
        scripts = scripts.filter { $0.value.pid != pid }
        webAreas = webAreas.filter { $0.key.pid != pid }
        profiles = profiles.filter { $0.key.pid != pid }
        unresponsiveUntil[pid] = nil
    }

    /// Drops cached titles/URLs (screen locked, asleep). Permission knowledge is kept.
    mutating func clearContent() {
        scripts = [:]
        webAreas = [:]
    }

    mutating func pruneWebAreas(now: Date) {
        webAreas = webAreas.filter { now.timeIntervalSince($0.value.fetchedAt) < Self.webAreaEntryLifetime }
        if webAreas.count > Self.maxWebAreaEntries {
            let keep = webAreas.sorted { $0.value.fetchedAt > $1.value.fetchedAt }.prefix(Self.maxWebAreaEntries)
            webAreas = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
    }

    mutating func pruneProfiles() {
        guard profiles.count > Self.maxProfileEntries else { return }
        let keep = profiles.sorted { $0.value.fetchedAt > $1.value.fetchedAt }.prefix(Self.maxProfileEntries)
        profiles = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
    }
}
