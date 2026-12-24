import Foundation
import TrackerCore
import TrackerIntelligence
import TrackerStorage

/// Status for the menu bar. Contains no titles, URLs or other details.
struct EngineStatus: Equatable {
    /// Samples are being recorded (enabled, not paused, Mac awake).
    var isTracking = false
    /// End of a timed pause.
    var pausedUntil: Date?
    /// Paused until the user resumes (`TrackerSettings.trackingEnabled == false`).
    var pausedIndefinitely = false
    /// Best guess of the current state (the time model decides only afterwards).
    var liveState: TimeState?
    var currentAppName: String?
    var currentProject: String?
    var currentCategoryID: String?
    /// Area of the current context (segment area, else the project's or work organization's area); nil = none.
    var currentAreaID: Int64?
    var currentActivity: ActivityType?
    /// The open context can be reassigned from the menu bar ("This belongs to…").
    var canAssignCurrent = false
    /// Since when the current app/context is in front without interruption.
    var currentSince: Date?
    var lastSampleAt: Date?

    var isPaused: Bool { pausedIndefinitely || pausedUntil != nil }
}

/// Counters that change with every sample (kept apart so that views reading `EngineDiagnostics`
/// are not updated every 5 s).
struct SamplingStats: Equatable {
    var samples = 0
    var segmentsStarted = 0
    var lastSampleAt: Date?
}

/// Content-free counters for the diagnostics screen.
struct EngineDiagnostics: Equatable {
    var databaseErrors = 0
    var llmAvailability: LLMAvailability?
    var llmQueueLength = 0
    var llmRequests = 0
    var llmErrors = 0
    var llmLastDuration: TimeInterval?
    var llmBusy = false
    var ocrCaptures = 0
    var ocrPermissionMissing = false
    var lastPurgeAt: Date?
    var lastBackupAt: Date?
    var lastBackupFile: String?
    /// Why the last backup failed (nil after a successful one). Shown in the menu bar and in "Diagnostics".
    var lastBackupError: String?
    var lastMaintenanceError: String?
}

/// What the app sees right now, for the diagnostics screen. RAM only, never stored.
struct LiveSnapshot: Equatable {
    var timestamp: Date
    /// Recording is paused or stopped (or the Mac sleeps): nothing was read, all other fields are empty.
    var trackingPaused = false
    var appName: String?
    var bundleID: String?
    var windowTitle: String?
    var urlHost: String?
    var documentName: String?
    var browserProfile: String?
    var isPrivateWindow = false
    var contentPending = false
    var contentWithheld = false
    var isPrivacyZone = false
    var idleSeconds: TimeInterval = 0
    var screenLocked = false
    var secureInput = false
    var microphoneInUse = false
    var cameraInUse = false
    var inMeeting = false
    var calendarEventRunning = false
    var backgroundWork: [String] = []
    var domain: String?
    var projectHint: String?
    var classification: Classification?
    var shouldAskLLM = false
}

/// The four CSV exports.
nonisolated enum ExportKind: String, CaseIterable, Identifiable {
    case segments
    case timeline
    case daySummaries
    case projectTotals

    var id: String { rawValue }

    var title: String {
        switch self {
        case .segments: "Segments"
        case .timeline: "Day Timeline"
        case .daySummaries: "Day Summaries"
        case .projectTotals: "Projects and Areas"
        }
    }

    var fileStem: String {
        switch self {
        case .segments: "segments"
        case .timeline: "timeline"
        case .daySummaries: "days"
        case .projectTotals: "projekte"
        }
    }
}

/// Source of samples. `nil` in the engine means `SystemMonitor.observe(now:)`; a replacement is only used
/// to drive the engine with scripted observations when testing it outside the app.
typealias ObservationSource = (Date) -> TrackerCore.Observation

/// A context waiting for the local LLM. RAM only.
struct LLMJob: Sendable {
    var window: WindowSnapshot
    var features: ContextFeatures
}

/// A segment whose insert failed (disk full, I/O error). RAM only; the insert is retried with the next event
/// of the segment and, once it is closed, with every later sample.
struct UnsavedSegment {
    var segment: ActivitySegment
    /// The context at the segment's start (for the bookkeeping after a successful insert).
    var context: OpenContext?
    var isClosed = false
}

/// A presence interval whose insert failed; retried like ``UnsavedSegment``.
struct UnsavedPresence {
    var interval: PresenceInterval
    var isClosed = false
}

/// The context of the open segment, as last classified. RAM only (holds the raw window).
struct OpenContext {
    var key: ContextKey
    var features: ContextFeatures
    var window: WindowSnapshot
    var ruleMatchedIDs: [Int64]
    var shouldAskLLM: Bool
    /// Effective classification (rules, LLM cache or manual review), never with a topic.
    var classification: Classification
    /// Since when this context is frontmost without interruption.
    var since: Date
    /// `TrackerEngine.configurationGeneration` at classification time; a different value forces a re-classification.
    var generation: Int
    /// Last detail written for the open segment, to avoid rewriting an unchanged detail.
    var writtenDetail: SegmentDetail?
    /// The rules filed the context under meetings: the calendar event may decide its project.
    var isMeeting: Bool = false
    /// Calendar event title the context was classified with (RAM only, never stored).
    var calendarEventTitle: String?
}

/// Error text for the UI. Never contains titles, URLs or other content.
nonisolated func engineErrorText(_ error: Error) -> String {
    if let error = error as? TrackerDatabaseError {
        return "Database error (\(error.kind.rawValue), code \(error.code))"
    }
    if let error = error as? LLMClassifierError {
        switch error {
        case .unavailable: return "Local AI unavailable"
        case .timeout: return "Local AI: timed out"
        case .contextWindowExceeded: return "Local AI: request too long"
        case .guardrailViolation: return "Local AI: safety filter"
        case .refusal: return "Local AI: response refused"
        case .rateLimited: return "Local AI: busy"
        case .unsupportedLanguage: return "Local AI: language not supported"
        case .decodingFailed: return "Local AI: unreadable response"
        case .generationFailed: return "Local AI: error"
        }
    }
    let nsError = error as NSError
    return "Error (\(nsError.domain) \(nsError.code))"
}
