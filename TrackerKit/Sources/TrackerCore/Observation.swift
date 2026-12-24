import Foundation

// MARK: - Raw observation (RAM only)
//
// Everything in this file is *raw* data. It must never be written to disk, logged or exported.
// The classification pipeline turns it into `Classification` + (24 h) `SegmentDetail`.

/// What the frontmost window shows right now.
public struct WindowSnapshot: Sendable, Equatable {
    public var bundleID: String
    public var appName: String
    public var pid: Int32
    /// AXTitle of the focused window.
    public var windowTitle: String?
    /// File path of the focused document (AXDocument, Finder target, Terminal working directory).
    public var documentPath: String?
    /// Full URL of the active browser tab or web view (AppleScript or AXWebArea/AXURL).
    public var url: String?
    /// Title of the active browser tab, if it differs from the window title.
    public var tabTitle: String?
    /// Browser profile name as detected in the toolbar (e.g. "Alex", "Agency").
    public var browserProfile: String?
    /// Private / incognito browser window.
    public var isPrivateWindow: Bool
    /// The focused UI element is a password field (AXSecureTextField).
    public var focusedElementIsSecure: Bool
    /// The browser URL of this window is still being fetched, so title, tab title and path were withheld
    /// for this sample (privacy: a page title is only released together with its URL). Consumers should
    /// treat the sample as "same as before / not known yet" rather than as a window without a URL.
    public var contentPending: Bool
    /// Fail-closed state of a browser / web-app window: the tracker cannot rule out that it shows a
    /// private window or a privacy-zone page (URL unreadable, private-window status unknown, or the title
    /// names a privacy-zone site). Title, tab title and path were dropped and the URL was reduced to
    /// "scheme://host". Such a window never gets details, LLM requests or OCR (`ContentAccessPolicy`).
    public var contentWithheld: Bool

    public init(
        bundleID: String,
        appName: String,
        pid: Int32,
        windowTitle: String? = nil,
        documentPath: String? = nil,
        url: String? = nil,
        tabTitle: String? = nil,
        browserProfile: String? = nil,
        isPrivateWindow: Bool = false,
        focusedElementIsSecure: Bool = false,
        contentPending: Bool = false,
        contentWithheld: Bool = false
    ) {
        self.bundleID = bundleID
        self.appName = appName
        self.pid = pid
        self.windowTitle = windowTitle
        self.documentPath = documentPath
        self.url = url
        self.tabTitle = tabTitle
        self.browserProfile = browserProfile
        self.isPrivateWindow = isPrivateWindow
        self.focusedElementIsSecure = focusedElementIsSecure
        self.contentPending = contentPending
        self.contentWithheld = contentWithheld
    }
}

/// Something that keeps working while the user does not type (Claude Code, transcription, export …).
public struct BackgroundWorkSignal: Sendable, Equatable, Hashable, Codable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        case claudeCode
        case aiChat
        case transcription
        case export
        case build
        case other
    }

    public var kind: Kind
    /// Short human label, e.g. "Claude Code", "MacWhisper". Never contains content.
    public var label: String
    /// Project folder name if known (e.g. Claude Code session working directory name).
    public var projectHint: String?

    public init(kind: Kind, label: String, projectHint: String? = nil) {
        self.kind = kind
        self.label = label
        self.projectHint = projectHint
    }
}

/// Machine-wide state at the moment of the observation.
public struct SystemSnapshot: Sendable, Equatable {
    /// Seconds since the last keyboard/mouse/trackpad event (CGEventSource). No key contents.
    public var idleSeconds: TimeInterval
    public var screenLocked: Bool
    /// Secure Event Input is on (a password field somewhere has focus).
    public var secureInputActive: Bool
    public var microphoneInUse: Bool
    public var cameraInUse: Bool
    /// A meeting app is in a call (Zoom meeting process, meet.google.com tab, …).
    public var meetingAppActive: Bool
    /// Title of the calendar event happening right now, if calendar access is granted.
    public var currentCalendarEventTitle: String?
    public var backgroundWork: [BackgroundWorkSignal]

    public init(
        idleSeconds: TimeInterval = 0,
        screenLocked: Bool = false,
        secureInputActive: Bool = false,
        microphoneInUse: Bool = false,
        cameraInUse: Bool = false,
        meetingAppActive: Bool = false,
        currentCalendarEventTitle: String? = nil,
        backgroundWork: [BackgroundWorkSignal] = []
    ) {
        self.idleSeconds = idleSeconds
        self.screenLocked = screenLocked
        self.secureInputActive = secureInputActive
        self.microphoneInUse = microphoneInUse
        self.cameraInUse = cameraInUse
        self.meetingAppActive = meetingAppActive
        self.currentCalendarEventTitle = currentCalendarEventTitle
        self.backgroundWork = backgroundWork
    }

    /// True when a meeting is going on: mic or camera busy *and* a meeting app is in a call.
    public var isInMeeting: Bool {
        meetingAppActive && (microphoneInUse || cameraInUse)
    }
}

/// One sample of the collector (taken every few seconds).
public struct Observation: Sendable, Equatable {
    public var timestamp: Date
    /// nil when no app is frontmost or the screen is locked.
    public var window: WindowSnapshot?
    public var system: SystemSnapshot

    public init(timestamp: Date, window: WindowSnapshot?, system: SystemSnapshot) {
        self.timestamp = timestamp
        self.window = window
        self.system = system
    }
}

// MARK: - Derived features

/// Features extracted from a `WindowSnapshot` by `TrackerClassification.FeatureExtractor`.
/// Fields marked *detail* are only kept for `detailRetention` (24 h).
public struct ContextFeatures: Sendable, Equatable, Hashable {
    public var bundleID: String
    public var appName: String
    public var isBrowser: Bool
    /// Lowercased host without "www.", e.g. "mail.google.com", "localhost".
    public var host: String?
    /// Registrable domain, e.g. "google.com", "sparkasse.de", "localhost". Long-term field.
    public var domain: String?
    public var isLocalhost: Bool
    /// Project folder / repo / workspace name derived from path or title.
    public var projectHint: String?
    /// E-mail address of the Google (or other) account visible in the title. *detail*
    public var accountEmail: String?
    /// Google multi-login index from "/u/N/" URLs.
    public var accountIndex: Int?
    public var browserProfile: String?
    /// Search query (Google/Bing/DuckDuckGo …). *detail*
    public var searchQuery: String?
    /// Title with counters/app suffixes removed, used for keys and the LLM. *detail*
    public var normalizedTitle: String?

    public init(
        bundleID: String,
        appName: String,
        isBrowser: Bool = false,
        host: String? = nil,
        domain: String? = nil,
        isLocalhost: Bool = false,
        projectHint: String? = nil,
        accountEmail: String? = nil,
        accountIndex: Int? = nil,
        browserProfile: String? = nil,
        searchQuery: String? = nil,
        normalizedTitle: String? = nil
    ) {
        self.bundleID = bundleID
        self.appName = appName
        self.isBrowser = isBrowser
        self.host = host
        self.domain = domain
        self.isLocalhost = isLocalhost
        self.projectHint = projectHint
        self.accountEmail = accountEmail
        self.accountIndex = accountIndex
        self.browserProfile = browserProfile
        self.searchQuery = searchQuery
        self.normalizedTitle = normalizedTitle
    }

    /// Identity of "the same thing on screen". A new segment starts when this changes.
    public var contextKey: ContextKey {
        ContextKey(
            bundleID: bundleID,
            domain: domain,
            projectHint: projectHint,
            browserProfile: browserProfile,
            title: normalizedTitle
        )
    }
}

/// Stable identity of a screen context. Hashable; used for segment merging and the LLM cache.
public struct ContextKey: Sendable, Hashable, Codable {
    public var bundleID: String
    public var domain: String?
    public var projectHint: String?
    public var browserProfile: String?
    public var title: String?

    public init(bundleID: String, domain: String?, projectHint: String?, browserProfile: String?, title: String?) {
        self.bundleID = bundleID
        self.domain = domain
        self.projectHint = projectHint
        self.browserProfile = browserProfile
        self.title = title
    }
}
