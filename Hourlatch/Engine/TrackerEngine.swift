import AppKit
import Foundation
import Observation
import TrackerClassification
// Selective imports: TrackerCore's `Observation` struct would otherwise shadow the Observation module
// that the @Observable macro expansion refers to.
import struct TrackerCore.Area
import struct TrackerCore.BatteryState
import struct TrackerCore.Classification
import struct TrackerCore.ClassificationRule
import struct TrackerCore.ContextFeatures
import struct TrackerCore.ContextKey
import struct TrackerCore.Project
import struct TrackerCore.SystemSnapshot
import struct TrackerCore.TrackerSettings
import TrackerIntelligence
import TrackerStorage
import TrackerSystem
import TrackerTimeModel

/// Values the `SystemMonitor` reads on every sample. Kept up to date by the engine.
final class MonitorConfiguration {
    var settings: TrackerSettings
    var projectNames: [String]

    init(settings: TrackerSettings, projectNames: [String]) {
        self.settings = settings
        self.projectNames = projectNames
    }
}

/// The capture engine (docs/09, section 4, #16): samples the frontmost window every few seconds,
/// classifies it, records segments and presence intervals, escalates unclear contexts to the local LLM,
/// and runs maintenance (24 h detail purge, daily backup).
///
/// Privacy: raw window data (titles, URLs, paths, OCR text) only lives in RAM here; it reaches the
/// database only as 24 h `SegmentDetail` and only when `ContentAccessPolicy.mayReadDetails` allows it.
/// Nothing is logged or printed.
///
/// The extensions in this folder hold the parts: sampling, persistence, LLM queue, maintenance,
/// timeline/queries, review, settings/control and export.
@MainActor
@Observable
final class TrackerEngine {
    enum StorageKey {
        /// End of a timed pause (survives a relaunch).
        static let pausedUntil = "pausedUntil"
    }

    // MARK: - Observable state (no raw content)

    /// Current settings (persisted as JSON in the database).
    var settings: TrackerSettings
    /// All projects, including archived ones.
    var projects: [Project] = []
    /// User and learned rules.
    var rules: [ClassificationRule] = []
    /// The user's areas including archived ones (docs/11).
    var areas: [Area] = []
    var status = EngineStatus()
    /// Timeline of the current tracking day (refreshed every 60 s while a window is visible, and on demand).
    var today: DayTimeline?
    /// Incremented whenever recorded data changed in a way views should reload (review, delete, refresh).
    var dataVersion = 0
    /// The training inbox ("Train") of `trainingPeriod`: uncertain time grouped by context, plus progress.
    var training = TrainingSummary()
    /// The period "Train" shows (default: this week).
    var trainingPeriod: TrainingPeriod = .thisWeek {
        didSet { if trainingPeriod != oldValue { refreshReview() } }
    }
    var diagnostics = EngineDiagnostics()
    var sampling = SamplingStats()
    /// Last error for the UI (content-free). Cleared once things work again (see `clearStaleError(at:)`).
    var lastError: String?
    /// When `lastError` was reported.
    var lastErrorAt: Date?
    var launchAtLogin = false
    let permissions: PermissionsManager

    // MARK: - Collaborators

    @ObservationIgnored let database: TrackerDatabase
    @ObservationIgnored let backupDirectory: URL
    @ObservationIgnored let monitor: SystemMonitor
    @ObservationIgnored let monitorConfiguration: MonitorConfiguration
    @ObservationIgnored let classifier = LocalLLMClassifier()
    @ObservationIgnored let screenReader = ScreenTextReader()
    /// Replaces `monitor.observe(now:)` (scripted observations for engine tests); nil in the app.
    @ObservationIgnored var observationSource: ObservationSource?

    // MARK: - Classification pipeline (rebuilt when settings, rules or projects change)

    @ObservationIgnored var extractor: FeatureExtractor
    @ObservationIgnored var ruleEngine: RuleEngine
    @ObservationIgnored var featureCache = FeatureCache(capacity: 64)
    @ObservationIgnored var configurationGeneration = 0

    // MARK: - Recording state (RAM)

    @ObservationIgnored var segments = SegmentAccumulator()
    @ObservationIgnored var presence = PresenceAccumulator()
    @ObservationIgnored var recent = RecentContext()
    @ObservationIgnored var pendingGate = PendingContentGate()
    /// Local segment IDs (accumulator) → database IDs, while the segment is open.
    @ObservationIgnored var segmentIDs: [UUID: Int64] = [:]
    /// Local presence IDs → database IDs, while the interval is open.
    @ObservationIgnored var presenceIDs: [UUID: Int64] = [:]
    /// Segments and presence intervals whose insert failed, by local ID (retried; bounded).
    @ObservationIgnored var unsavedSegments: [UUID: UnsavedSegment] = [:]
    @ObservationIgnored var unsavedPresence: [UUID: UnsavedPresence] = [:]
    @ObservationIgnored var openContext: OpenContext?
    /// A manual review of the open context: keeps rules/LLM from overwriting it while it stays in front.
    @ObservationIgnored var manualOverride: (key: ContextKey, classification: Classification)?
    /// Today's segment IDs per context (for applying a late LLM answer to all of them).
    @ObservationIgnored var contextSegments: [ContextKey: [Int64]] = [:]
    /// Features of recent segments (RAM, bounded, dropped after the detail retention) for learning from reviews.
    @ObservationIgnored var segmentFeatures: [Int64: (features: ContextFeatures, at: Date)] = [:]
    /// Start of the tracking day `contextSegments` belongs to.
    @ObservationIgnored var trackingDay: DateInterval
    /// Short content-free lines about the last contexts ("Code → acme"), as context for the LLM.
    @ObservationIgnored var recentLines: [String] = []

    // MARK: - LLM state (RAM)

    @ObservationIgnored var llmQueue = EscalationQueue<ContextKey, LLMJob>(capacity: 12)
    /// Answers (from the LLM or its 24 h cache) per context, without topic.
    @ObservationIgnored var llmResults: [ContextKey: Classification] = [:]
    /// Sanitized topics from the LLM per context (go to the 24 h detail only).
    @ObservationIgnored var llmTopics: [ContextKey: String] = [:]
    /// Contexts whose cache lookup found nothing (avoids a database lookup per sample).
    @ObservationIgnored var llmCacheMisses: Set<ContextKey> = []
    /// Contexts the LLM failed on, with the time (retried after a while).
    @ObservationIgnored var llmFailures: [ContextKey: Date] = [:]
    @ObservationIgnored var llmInFlight: ContextKey?
    @ObservationIgnored var llmTask: Task<Void, Never>?
    @ObservationIgnored var llmPrewarmed = false
    @ObservationIgnored var llmAvailabilityCheckedAt: Date = .distantPast
    /// Machine state of the last sample (idle, lock) for the AI resource guard.
    @ObservationIgnored var lastSystem: SystemSnapshot?
    /// Battery state, read at most once a minute.
    @ObservationIgnored var battery: (state: BatteryState, readAt: Date)?

    // MARK: - Loops and flags

    @ObservationIgnored var samplingTask: Task<Void, Never>?
    @ObservationIgnored var maintenanceTask: Task<Void, Never>?
    @ObservationIgnored var refreshTask: Task<Void, Never>?
    /// Refreshes `today` at every start of a tracking day (see `scheduleDayChangeRefresh()`).
    @ObservationIgnored var dayChangeTask: Task<Void, Never>?
    @ObservationIgnored var quickTickTask: Task<Void, Never>?
    @ObservationIgnored var maintenanceRunning = false
    /// Number of errors reported so far (a tick without a new one may clear `lastError`).
    @ObservationIgnored var reportedErrorCount = 0
    @ObservationIgnored var isStarted = false
    @ObservationIgnored var isAsleep = false
    @ObservationIgnored var lastTickAt: Date?
    /// Last re-check of the Accessibility permission while it is missing.
    @ObservationIgnored var accessibilityCheckedAt: Date = .distantPast
    @ObservationIgnored var visibleViewCount = 0
    /// The menu bar panel is open (its glance at the tracker is not recorded, see `MenuBarGlance`).
    @ObservationIgnored var menuBarPanelOpen = false
    /// When `today` was last rebuilt (the menu bar work time refreshes it about once a minute).
    @ObservationIgnored var todayRefreshedAt: Date = .distantPast
    @ObservationIgnored var samplingActivity: NSObjectProtocol?
    @ObservationIgnored var pauseTimerTask: Task<Void, Never>?
    /// End of a timed pause (mirrored into `status`).
    @ObservationIgnored var pausedUntil: Date?

    // MARK: - Creation

    /// Opens the database (path from `PTT_DATABASE_PATH`, backups in `PTT_BACKUP_DIR`, else the defaults).
    static func makeDefault() throws -> TrackerEngine {
        let environment = ProcessInfo.processInfo.environment
        let databaseURL = environment["PTT_DATABASE_PATH"].flatMap(Self.fileURL(fromEnvironment:))
            ?? TrackerDatabase.defaultURL()
        let backupURL = environment["PTT_BACKUP_DIR"].flatMap(Self.fileURL(fromEnvironment:))
            ?? TrackerDatabase.defaultBackupDirectory()
        let database = try TrackerDatabase(url: databaseURL)
        return TrackerEngine(database: database, backupDirectory: backupURL)
    }

    /// True when the database location was overridden (development / tests).
    static var usesCustomDatabase: Bool {
        ProcessInfo.processInfo.environment["PTT_DATABASE_PATH"].map { !$0.isEmpty } ?? false
    }

    private static func fileURL(fromEnvironment value: String) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)
    }

    init(database: TrackerDatabase, backupDirectory: URL) {
        self.database = database
        self.backupDirectory = backupDirectory

        var startupError: String?
        let settings: TrackerSettings
        do {
            settings = try database.loadSettings()
        } catch {
            settings = TrackerSettings()
            startupError = engineErrorText(error)
        }
        let projects = (try? database.projects(includeArchived: true)) ?? []
        let rules = (try? database.rules()) ?? []
        let areas = (try? database.areas(includeArchived: true)) ?? []

        self.settings = settings
        self.projects = projects
        self.rules = rules
        self.areas = areas
        let configuration = MonitorConfiguration(settings: settings, projectNames: projects.map(\.name))
        self.monitorConfiguration = configuration
        self.monitor = SystemMonitor(
            settings: { configuration.settings },
            knownProjects: { configuration.projectNames }
        )
        self.permissions = PermissionsManager()
        self.extractor = FeatureExtractor(settings: settings, projects: projects)
        self.ruleEngine = RuleEngine(settings: settings, rules: rules, projects: projects, areas: areas)
        self.trackingDay = DayBoundary.interval(containing: Date(), boundaryHour: settings.dayBoundaryHour)
        self.lastError = startupError
        self.lastErrorAt = startupError == nil ? nil : Date()
    }

    // MARK: - Lifecycle

    /// Starts monitoring, sampling and maintenance. Idempotent.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        monitor.onEvent = { [weak self] event in
            self?.handle(event)
        }
        pausedUntil = (try? database.date(forKey: StorageKey.pausedUntil)) ?? nil
        if let until = pausedUntil, until <= Date() {
            pausedUntil = nil
            try? database.setDate(nil, forKey: StorageKey.pausedUntil)
        }
        refreshLaunchAtLogin()
        permissions.refresh()
        checkLLMAvailability(force: true)
        diagnostics.lastBackupAt = (try? database.date(forKey: TrackerDatabase.SettingsKey.lastBackupAt)) ?? nil
        diagnostics.lastPurgeAt = (try? database.date(forKey: TrackerDatabase.SettingsKey.lastPurgeAt)) ?? nil

        if isTrackingAllowed(at: Date()) {
            beginTracking()
        } else if pausedUntil != nil {
            schedulePauseEnd()
        }
        startMaintenanceLoop()
        scheduleDayChangeRefresh()
        runMaintenance(allowFirstBackup: false)
        refreshToday()
        refreshReview()
        updateStatus(observation: nil)
    }

    /// Closes the open segment and presence intervals (app quits or the Mac powers off).
    func shutdown() {
        let now = Date()
        closeRecording(at: now)
        samplingTask?.cancel()
        samplingTask = nil
        maintenanceTask?.cancel()
        refreshTask?.cancel()
        dayChangeTask?.cancel()
        quickTickTask?.cancel()
        llmTask?.cancel()
        monitor.stop()
        endSamplingActivity()
    }

    /// Whether samples should be recorded now (enabled and not in a timed pause).
    func isTrackingAllowed(at now: Date) -> Bool {
        guard settings.trackingEnabled else { return false }
        if let pausedUntil, pausedUntil > now { return false }
        return true
    }

    /// Starts the monitor and the sampling loop.
    func beginTracking() {
        // Everything was closed when tracking ended; start from a clean state so a pause is not
        // recorded as idle time.
        segments = SegmentAccumulator()
        presence = PresenceAccumulator()
        pendingGate.reset()
        monitor.start()
        beginSamplingActivity()
        startSamplingLoop()
    }

    /// Stops sampling and the monitor; closes everything that is open.
    func endTracking(at now: Date) {
        closeRecording(at: now)
        samplingTask?.cancel()
        samplingTask = nil
        quickTickTask?.cancel()
        quickTickTask = nil
        monitor.stop()
        endSamplingActivity()
    }

    /// Keeps App Nap from stretching the 5 s samples of this background (menu bar) app.
    /// Idle system sleep stays allowed.
    private func beginSamplingActivity() {
        guard samplingActivity == nil else { return }
        samplingActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "Time tracking every 5 seconds"
        )
    }

    private func endSamplingActivity() {
        if let samplingActivity {
            ProcessInfo.processInfo.endActivity(samplingActivity)
        }
        samplingActivity = nil
    }

    // MARK: - Configuration

    /// Rebuilds feature extraction and rules after settings, rules or projects changed.
    func rebuildPipeline() {
        extractor = FeatureExtractor(settings: settings, projects: projects)
        ruleEngine = RuleEngine(settings: settings, rules: rules, projects: projects, areas: areas)
        featureCache.removeAll()
        llmCacheMisses.removeAll()
        configurationGeneration += 1
        monitorConfiguration.settings = settings
        monitorConfiguration.projectNames = projects.map(\.name)
    }

    func reloadProjects() {
        do {
            projects = try database.projects(includeArchived: true)
        } catch {
            report(error)
        }
        rebuildPipeline()
    }

    func reloadAreas() {
        do {
            areas = try database.areas(includeArchived: true)
        } catch {
            report(error)
        }
        rebuildPipeline()
    }

    func reloadRules() {
        do {
            rules = try database.rules()
        } catch {
            report(error)
        }
        rebuildPipeline()
    }

    /// An error stays visible at least this long, then disappears once a sample or maintenance run worked.
    static let errorDisplayDuration: TimeInterval = 2 * 60

    /// Records a content-free error for the UI.
    func report(_ error: Error) {
        if error is TrackerDatabaseError { diagnostics.databaseErrors += 1 }
        showError(engineErrorText(error))
    }

    /// Shows a content-free error text in the menu bar and in "Diagnostics".
    func showError(_ text: String) {
        reportedErrorCount += 1
        lastError = text
        lastErrorAt = Date()
    }

    /// Clears an error that was shown for at least `errorDisplayDuration`. Called after a sample or maintenance
    /// run without a new error, so a transient failure does not stay red until the next restart.
    func clearStaleError(at now: Date) {
        guard lastError != nil else { return }
        if let reportedAt = lastErrorAt, now >= reportedAt, now.timeIntervalSince(reportedAt) < Self.errorDisplayDuration {
            return
        }
        lastError = nil
        lastErrorAt = nil
    }

    // MARK: - UI visibility

    /// Views call this while they are visible; the timeline and the review list are refreshed every 60 s
    /// while any view is.
    func viewAppeared() {
        visibleViewCount += 1
        if visibleViewCount == 1 {
            refreshToday()
            refreshReview()
            startRefreshLoop()
        }
    }

    /// The menu bar panel opened or closed (it activates the tracker; see `MenuBarGlance`).
    func menuBarPanelOpened() { menuBarPanelOpen = true }
    func menuBarPanelClosed() { menuBarPanelOpen = false }

    /// Bundle ID of the tracker itself.
    static let ownBundleID = Bundle.main.bundleIdentifier

    func viewDisappeared() {
        visibleViewCount = max(0, visibleViewCount - 1)
        if visibleViewCount == 0 {
            refreshTask?.cancel()
            refreshTask = nil
        }
    }

    private func startRefreshLoop() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60), tolerance: .seconds(5))
                guard !Task.isCancelled, let self else { return }
                self.refreshToday()
                // New uncertain segments (e.g. without LLM answers) must reach the "Train" badge and the menu count too.
                self.refreshReview()
            }
        }
    }
}
