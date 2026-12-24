import AppKit
@preconcurrency import ApplicationServices
import Foundation
import TrackerCore

/// Collects what is on screen and what the machine is doing, for the 5-second sampling loop.
///
/// `observe()` is synchronous and cheap (a handful of Accessibility round trips, typically < 5 ms).
/// Everything slow runs on background queues and is cached:
/// - browser URLs via AppleScript (Safari/Chrome, dedicated serial queue, refreshed on title change
///   or every 10 s) and via the Accessibility web area (Orbit, Safari web apps, fallback);
/// - browser profile (once per window), microphone/camera/meeting state (every 5 s),
///   background work (every 15 s), calendar (every 60 s).
///
/// Privacy: privacy-zone apps get no title/path/URL beyond "scheme://host"; privacy-zone hosts are
/// reduced the same way; while a browser URL is still unknown its title is withheld. Nothing here is
/// logged or written anywhere.
@MainActor
public final class SystemMonitor {
    /// Same type as the module-level `SystemEvent`.
    public typealias SystemEvent = TrackerSystem.SystemEvent

    /// Lock/sleep/session changes and app switches. Called on the main actor.
    public var onEvent: ((SystemEvent) -> Void)?

    /// True between `start()` and `stop()`.
    public private(set) var isRunning = false

    // MARK: Configuration

    let settingsProvider: @MainActor () -> TrackerSettings
    let knownProjectsProvider: @MainActor () -> [String]

    // MARK: Workers

    let scriptReader = BrowserScriptReader()
    let axQueue = DispatchQueue(label: "Hourlatch.TrackerSystem.accessibility", qos: .utility)
    let pollQueue = DispatchQueue(label: "Hourlatch.TrackerSystem.poll", qos: .utility)
    let calendarQueue = DispatchQueue(label: "Hourlatch.TrackerSystem.calendar", qos: .utility)
    let backgroundDetector: BackgroundWorkDetector
    let calendarReader = CalendarReader()

    // MARK: State (main actor)

    var session = SessionState()
    var media = MediaDevices.Sample()
    var meetingSignals = MeetingDetector.Signals()
    var lastMeetRoomSeen: Date?
    var backgroundWork: [BackgroundWorkSignal] = []
    var calendarCandidates: [CalendarEventCandidate] = []
    var caches = WindowCaches()
    var accessibilityTrusted = false
    var accessibilityCheckedAt = Date.distantPast
    var lastMediaPoll: Date?
    var lastBackgroundPoll: Date?
    var lastCalendarPoll: Date?
    var observerTokens: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    var lockObserver: DistributedLockObserver?
    var pollTasks: [Task<Void, Never>] = []

    /// - Parameters:
    ///   - settings: current settings (read on every sample and poll, so changes apply immediately).
    ///   - knownProjects: names of existing projects, used to map Claude Code sessions to projects.
    public convenience init(
        settings: @escaping @MainActor () -> TrackerSettings,
        knownProjects: @escaping @MainActor () -> [String]
    ) {
        self.init(settings: settings, knownProjects: knownProjects, backgroundDetector: BackgroundWorkDetector())
    }

    init(
        settings: @escaping @MainActor () -> TrackerSettings,
        knownProjects: @escaping @MainActor () -> [String],
        backgroundDetector: BackgroundWorkDetector
    ) {
        self.settingsProvider = settings
        self.knownProjectsProvider = knownProjects
        self.backgroundDetector = backgroundDetector
        AccessibilityReader.configureGlobalTimeout()
        _ = session.sync(screenLockedNow: InputActivity.sessionReportsScreenLocked())
    }

    isolated deinit {
        for task in pollTasks { task.cancel() }
        unregisterObservers()
    }

    // MARK: Lifecycle

    /// Registers for lock/sleep/session/app notifications and starts the background polls.
    public func start() {
        guard !isRunning else { return }
        isRunning = true
        registerObservers()
        for event in session.sync(screenLockedNow: InputActivity.sessionReportsScreenLocked()) {
            onEvent?(event)
        }
        startPolling()
    }

    /// Stops all polls and notifications and drops every cached value.
    public func stop() {
        guard isRunning else { return }
        isRunning = false
        for task in pollTasks { task.cancel() }
        pollTasks = []
        unregisterObservers()
        caches = WindowCaches()
        media = MediaDevices.Sample()
        meetingSignals = MeetingDetector.Signals()
        lastMeetRoomSeen = nil
        backgroundWork = []
        calendarCandidates = []
    }

    /// Triggers the media, background-work and calendar polls right away (e.g. after wake).
    public func refreshNow() {
        Task { await pollMedia() }
        Task { await pollBackgroundWork() }
        Task { await pollCalendar() }
    }

    // MARK: Sampling

    /// One sample of the frontmost window and the machine state. Synchronous and cheap; slow values
    /// come from caches. `window` is nil while the screen is locked/asleep or no app is frontmost.
    public func observe(now: Date = Date()) -> Observation {
        let settings = settingsProvider()
        var window: WindowSnapshot?
        if !session.hidesWindow, let app = NSWorkspace.shared.frontmostApplication, !app.isTerminated {
            window = windowSnapshot(of: app, settings: settings, now: now)
        }
        let system = SystemSnapshot(
            idleSeconds: InputActivity.secondsSinceLastInput(),
            screenLocked: session.reportsLocked,
            secureInputActive: InputActivity.isSecureInputEnabled(),
            microphoneInUse: media.microphoneInUse,
            cameraInUse: media.cameraInUse,
            meetingAppActive: MeetingDetector.isMeetingAppActive(
                signals: meetingSignals, lastMeetRoomSeen: lastMeetRoomSeen, now: now
            ),
            currentCalendarEventTitle: settings.calendarEnabled
                ? CalendarEventPicker.currentTitle(in: calendarCandidates, at: now)
                : nil,
            backgroundWork: backgroundWork
        )
        return Observation(timestamp: now, window: window, system: system)
    }

    /// Lock state as reported in `SystemSnapshot.screenLocked`.
    public var isScreenLocked: Bool { session.reportsLocked }

    /// Content-free status for a diagnostics screen.
    public var diagnostics: SystemMonitorDiagnostics {
        SystemMonitorDiagnostics(
            isRunning: isRunning,
            accessibilityTrusted: AXIsProcessTrusted(),
            safariAutomation: caches.scriptPermissions[BrowserCatalog.safari],
            chromeAutomation: caches.scriptPermissions[BrowserCatalog.chrome],
            screenLocked: session.reportsLocked,
            microphoneInUse: media.microphoneInUse,
            cameraInUse: media.cameraInUse,
            backgroundWorkCount: backgroundWork.count,
            lastMediaPoll: lastMediaPoll,
            lastBackgroundPoll: lastBackgroundPoll,
            lastCalendarPoll: lastCalendarPoll,
            unresponsiveAppCount: caches.unresponsiveUntil.count
        )
    }

    // MARK: Helpers

    /// Runs `work` on `queue` and returns its result to the caller's actor.
    nonisolated static func perform<T: Sendable>(on queue: DispatchQueue, _ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    /// Bundle ID (or executable name for apps without one) and display name.
    static func identity(of app: NSRunningApplication) -> (bundleID: String, appName: String) {
        let bundleID = app.bundleIdentifier
            ?? app.executableURL?.lastPathComponent
            ?? "pid.\(app.processIdentifier)"
        return (bundleID, app.localizedName ?? bundleID)
    }
}

/// Content-free state of the monitor (no titles, URLs or names), e.g. for a diagnostics view.
public struct SystemMonitorDiagnostics: Sendable, Equatable {
    public var isRunning: Bool
    public var accessibilityTrusted: Bool
    /// Last Automation status seen by the Safari URL reader (nil = not checked yet).
    public var safariAutomation: PermissionStatus?
    /// Last Automation status seen by the Chrome URL reader (nil = not checked yet).
    public var chromeAutomation: PermissionStatus?
    public var screenLocked: Bool
    public var microphoneInUse: Bool
    public var cameraInUse: Bool
    public var backgroundWorkCount: Int
    public var lastMediaPoll: Date?
    public var lastBackgroundPoll: Date?
    public var lastCalendarPoll: Date?
    /// Apps currently skipped because they did not answer Accessibility requests in time.
    public var unresponsiveAppCount: Int
}
