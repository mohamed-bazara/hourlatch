import Foundation

/// Maps a browser profile name (as shown in the toolbar) to work/private.
public struct BrowserProfileRule: Sendable, Equatable, Hashable, Codable {
    /// Case-insensitive substring of the profile name.
    public var profileName: String
    public var scope: Scope
    /// Organization for work profiles ("Agency", "Products").
    public var organization: String?
    /// Catch-all project for this profile, e.g. "Products – General".
    public var defaultProject: String?

    public init(profileName: String, scope: Scope, organization: String? = nil, defaultProject: String? = nil) {
        self.profileName = profileName
        self.scope = scope
        self.organization = organization
        self.defaultProject = defaultProject
    }
}

/// Maps a Google (or other) account to work/private.
public struct AccountRule: Sendable, Equatable, Hashable, Codable {
    /// Full e-mail address (case-insensitive) or a domain like "@agency.de".
    public var emailPattern: String
    public var scope: Scope
    public var organization: String?

    public init(emailPattern: String, scope: Scope, organization: String? = nil) {
        self.emailPattern = emailPattern
        self.scope = scope
        self.organization = organization
    }
}

/// A process whose CPU usage counts as background work (keeps you "present" up to 7 min without input).
public struct BackgroundProcessRule: Sendable, Equatable, Hashable, Codable {
    /// Case-insensitive substring of the process name.
    public var processName: String
    public var kind: BackgroundWorkSignal.Kind
    public var label: String
    /// Minimum CPU % (of one core) averaged over the sampling window.
    public var minCPUPercent: Double

    public init(processName: String, kind: BackgroundWorkSignal.Kind, label: String, minCPUPercent: Double) {
        self.processName = processName
        self.kind = kind
        self.label = label
        self.minCPUPercent = minCPUPercent
    }
}

/// All user-tunable settings. Stored as JSON in the database. The defaults are neutral examples; personal
/// values (profiles, accounts, areas) live only in the local database.
public struct TrackerSettings: Sendable, Equatable, Codable {
    // MARK: Time model (docs/09, section 2)
    public var distractionThreshold: TimeInterval = 60
    public var distractionToPauseThreshold: TimeInterval = 5 * 60
    public var idleAwayThreshold: TimeInterval = 3 * 60
    public var idleAwayThresholdWithBackgroundWork: TimeInterval = 7 * 60
    public var awayToPauseThreshold: TimeInterval = 20 * 60
    public var lockToPauseThreshold: TimeInterval = 5 * 60
    public var personalThreshold: TimeInterval = 60
    /// Unassigned time up to this long between two segments of the same project counts for the project (0 = off).
    public var projectGapThreshold: TimeInterval = 5 * 60
    public var workdayStartMinimumWork: TimeInterval = 5 * 60
    /// Hour (0–23) at which a new day starts.
    public var dayBoundaryHour: Int = 3
    public var meetingPrepWindow: TimeInterval = 30 * 60

    // MARK: Collection
    public var sampleInterval: TimeInterval = 5
    /// Idle time from which an idle presence interval is recorded (thresholds are applied later).
    public var idleRecordingThreshold: TimeInterval = 30
    public var trackingEnabled: Bool = true
    /// Show today's work time ("3:25") next to the menu bar symbol.
    public var showWorkTimeInMenuBar: Bool = true

    // MARK: Retention & backup (docs/09, section 1.2 / 1.3)
    public var detailRetention: TimeInterval = 24 * 60 * 60
    public var backupEnabled: Bool = true
    public var backupKeepCount: Int = 14

    // MARK: Context
    public var browserProfiles: [BrowserProfileRule] = [
        BrowserProfileRule(profileName: "Persönlich", scope: .personal),
        BrowserProfileRule(profileName: "Privat", scope: .personal),
        BrowserProfileRule(profileName: "Personal", scope: .personal),
        BrowserProfileRule(profileName: "Agency", scope: .work, organization: "Agency", defaultProject: "Agency – General"),
        BrowserProfileRule(profileName: "Products", scope: .work, organization: "Products", defaultProject: "Products – General"),
    ]
    public var accountRules: [AccountRule] = []
    /// Folders whose direct sub-folders are client projects (e.g. "~/Documents/Agency").
    public var projectRoots: [String] = []
    public var defaultWorkOrganization: String = "Agency"
    /// Catch-all project for unclear work research.
    public var fallbackProjectName: String = "Other"
    /// How long a code project stays "current" for localhost attribution.
    public var localhostAttributionWindow: TimeInterval = 30 * 60

    // MARK: Background work
    public var backgroundProcesses: [BackgroundProcessRule] = [
        BackgroundProcessRule(processName: "whisper", kind: .transcription, label: "Whisper", minCPUPercent: 20),
        BackgroundProcessRule(processName: "MacWhisper", kind: .transcription, label: "MacWhisper", minCPUPercent: 20),
        BackgroundProcessRule(processName: "ffmpeg", kind: .export, label: "ffmpeg", minCPUPercent: 20),
        BackgroundProcessRule(processName: "Compressor", kind: .export, label: "Export", minCPUPercent: 20),
        BackgroundProcessRule(processName: "HandBrake", kind: .export, label: "HandBrake", minCPUPercent: 20),
        BackgroundProcessRule(processName: "CapCut", kind: .export, label: "CapCut-Export", minCPUPercent: 60),
        BackgroundProcessRule(processName: "xcodebuild", kind: .build, label: "Xcode-Build", minCPUPercent: 20),
        BackgroundProcessRule(processName: "swift-frontend", kind: .build, label: "Swift-Build", minCPUPercent: 20),
        BackgroundProcessRule(processName: "Claude Helper (Renderer)", kind: .aiChat, label: "Claude-Chat", minCPUPercent: 15),
    ]
    /// Claude Code session files modified within this window count as "agent running".
    public var claudeCodeActivityWindow: TimeInterval = 90

    // MARK: Privacy & AI
    public var privacyZones: PrivacyZones = .defaults
    /// ``PrivacyZones/defaultsRevision`` the stored `privacyZones` were last migrated to. On load, default
    /// entries added in later revisions are merged in once (``decodeMerged(from:)``), so entries the user
    /// removed stay removed.
    public var privacyZonesRevision: Int = PrivacyZones.defaultsRevision
    public var llmEnabled: Bool = true
    public var ocrEnabled: Bool = true
    /// Minimum seconds between two OCR captures.
    public var ocrMinInterval: TimeInterval = 120
    /// A context must be on screen this long before the LLM is asked (docs/11: ≥ 30 s).
    public var llmMinContextDuration: TimeInterval = 30
    /// Revision of the general defaults the stored settings were last migrated to (``decodeMerged(from:)``).
    /// Revision 2: `llmMinContextDuration` 20 s → 30 s.
    public var settingsRevision: Int = TrackerSettings.currentSettingsRevision
    public static let currentSettingsRevision = 2
    public var calendarEnabled: Bool = true

    public init() {}
}
