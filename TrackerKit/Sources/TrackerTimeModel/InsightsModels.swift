import Foundation
import TrackerCore

// Value types for the "Today", "History" and "Projects" screens (docs/10 section 5). Built by ``InsightsBuilder``.

// MARK: - One day

/// Key figures of one tracking day, ready for cards and charts.
public struct DayStats: Sendable, Equatable, Codable, Identifiable {
    /// The tracking day (boundary to boundary).
    public var day: DateInterval
    /// False for the running day: its work end and totals are still provisional.
    public var isComplete: Bool
    /// Time per final state.
    public var work: TimeInterval
    public var meeting: TimeInterval
    public var distraction: TimeInterval
    public var pause: TimeInterval
    public var away: TimeInterval
    public var personal: TimeInterval
    /// Work + meeting ("Arbeitszeit").
    public var totalWork: TimeInterval
    public var workStart: Date?
    public var workEnd: Date?
    /// Work start as wall-clock minutes after midnight of the calendar date on which the tracking day starts.
    /// Values ≥ 1440 lie after midnight (1530 = 01:30 the next morning), so the scale runs without a jump
    /// through midnight up to the next day boundary (with a 03:00 boundary: 180 ..< 1620).
    public var workStartMinute: Double?
    /// Work end on the same scale as ``workStartMinute``.
    public var workEndMinute: Double?
    /// Longest uninterrupted work run of the day (any length; meetings interrupt).
    public var longestFocus: TimeInterval
    /// When the longest work run happened.
    public var longestFocusInterval: DateInterval?
    /// Work runs of at least the focus minimum (default 25 min), in time order.
    public var focusSessions: [DateInterval]
    public var distractionCount: Int
    public var pauseCount: Int
    public var meetingCount: Int
    /// App changes inside work blocks.
    public var contextSwitches: Int

    public var id: Date { day.start }
    /// The day has a work start.
    public var isWorkDay: Bool { workStart != nil }
    public var focusSessionCount: Int { focusSessions.count }
    /// Total time in focus sessions.
    public var focusTime: TimeInterval { focusSessions.reduce(0) { $0 + $1.duration } }

    /// Derives the figures from a built ``DayTimeline``.
    /// - Parameters:
    ///   - calendar: Used for the wall-clock minutes (time zone).
    ///   - focusMinimum: Minimum length of a focus session.
    public init(timeline: DayTimeline, calendar: Calendar = .current, focusMinimum: TimeInterval = DayTimeline.defaultFocusMinimum) {
        let summary = timeline.summary
        day = timeline.day
        isComplete = timeline.isComplete
        work = summary.duration(of: .work)
        meeting = summary.duration(of: .meeting)
        distraction = summary.duration(of: .distraction)
        pause = summary.duration(of: .pause)
        away = summary.duration(of: .away)
        personal = summary.duration(of: .personal)
        totalWork = summary.totalWork
        workStart = summary.workStart
        workEnd = summary.workEnd
        workStartMinute = summary.workStart.map { InsightsClock.minute(of: $0, dayStart: timeline.day.start, calendar: calendar) }
        workEndMinute = summary.workEnd.map { InsightsClock.minute(of: $0, dayStart: timeline.day.start, calendar: calendar) }

        let runs = timeline.workRuns()
        var longest: DateInterval?
        for run in runs where run.duration > (longest?.duration ?? 0) { longest = run }
        longestFocus = longest?.duration ?? 0
        longestFocusInterval = longest
        focusSessions = runs.filter { $0.duration >= focusMinimum }

        distractionCount = summary.distractionCount
        pauseCount = summary.pauseCount
        meetingCount = summary.meetingCount
        contextSwitches = summary.contextSwitches
    }
}

// MARK: - Period building blocks

/// Sums over all days of a period.
public struct PeriodTotals: Sendable, Equatable, Codable {
    public var work: TimeInterval = 0
    public var meeting: TimeInterval = 0
    public var distraction: TimeInterval = 0
    public var pause: TimeInterval = 0
    public var away: TimeInterval = 0
    public var personal: TimeInterval = 0
    /// Work + meeting.
    public var totalWork: TimeInterval = 0
    public var distractionCount = 0
    public var pauseCount = 0
    public var meetingCount = 0
    public var contextSwitches = 0
    public var focusSessionCount = 0
    /// Total time in focus sessions.
    public var focusTime: TimeInterval = 0

    public init() {}
}

/// A contiguous window of clock hours, e.g. 5:00–8:00. May wrap around midnight (23:00–1:00).
public struct HourWindow: Sendable, Equatable, Codable {
    /// First hour, 0...23.
    public var startHour: Int
    /// Number of hours (2 or 3).
    public var hourCount: Int
    /// Average work minutes per hour inside the window (per work day).
    public var averageMinutesPerHour: Double

    public init(startHour: Int, hourCount: Int, averageMinutesPerHour: Double) {
        self.startHour = startHour
        self.hourCount = hourCount
        self.averageMinutesPerHour = averageMinutesPerHour
    }

    /// Hour after the window, 0...23 ("5:00–8:00": 8).
    public var endHour: Int { (startHour + hourCount) % 24 }

    /// Whether a clock hour (0...23) lies in the window – for highlighting chart bars.
    public func contains(hour: Int) -> Bool {
        let offset = ((hour - startHour) % 24 + 24) % 24
        return offset < hourCount
    }
}

/// Focus figures of a period.
public struct FocusStats: Sendable, Equatable, Codable {
    /// Longest uninterrupted work run of any day.
    public var longest: TimeInterval = 0
    /// When it happened.
    public var longestInterval: DateInterval?
    /// The tracking day it belongs to.
    public var longestDay: DateInterval?
    /// Focus sessions (≥ focus minimum) over all days.
    public var sessionCount = 0
    /// Time in focus sessions over all days.
    public var sessionTime: TimeInterval = 0
    /// Focus sessions per work day (over the averaged work days, see ``PeriodInsights/averagedWorkDayCount``).
    public var averageSessionsPerWorkDay: Double = 0

    public init() {}
}

/// An app or website by distraction time.
public struct DistractionSource: Sendable, Equatable, Codable, Identifiable {
    /// Domain if the distraction blocks had one, else the bundle ID (or app name).
    public var id: String
    /// Display text: the domain if present, else the app name.
    public var label: String
    public var appName: String?
    public var bundleID: String?
    public var domain: String?
    /// Total time of the distraction blocks.
    public var time: TimeInterval
    /// Number of distraction blocks.
    public var count: Int

    public init(id: String, label: String, appName: String?, bundleID: String?, domain: String?, time: TimeInterval, count: Int) {
        self.id = id
        self.label = label
        self.appName = appName
        self.bundleID = bundleID
        self.domain = domain
        self.time = time
        self.count = count
    }
}

/// Time of one activity type (sorted lists for charts).
public struct ActivityTime: Sendable, Equatable, Codable, Identifiable {
    public var activity: ActivityType
    public var time: TimeInterval

    public init(activity: ActivityType, time: TimeInterval) {
        self.activity = activity
        self.time = time
    }

    public var id: ActivityType { activity }
    /// Display name ("Implementation", "Meeting Prep" …).
    public var name: String { TimeModelLabels.name(of: activity) }
}

/// Work time of one project on one day.
public struct ProjectDayTotal: Sendable, Equatable, Codable, Identifiable {
    public var day: DateInterval
    public var total: TimeInterval
    public var byActivity: [ActivityType: TimeInterval]

    public init(day: DateInterval, total: TimeInterval, byActivity: [ActivityType: TimeInterval]) {
        self.day = day
        self.total = total
        self.byActivity = byActivity
    }

    public var id: Date { day.start }
}

/// Work + meeting time of one project over a period, with a per-day series for the detail view.
public struct ProjectStats: Sendable, Equatable, Codable, Identifiable {
    /// `nil` = work without a project.
    public var projectName: String?
    /// Dominant organization (by time).
    public var organization: String?
    public var total: TimeInterval
    public var byActivity: [ActivityType: TimeInterval]
    /// Number of meeting blocks attributed to the project.
    public var meetingCount: Int
    /// One entry per day of the period (including days without time), in the order of ``PeriodInsights/days``.
    public var days: [ProjectDayTotal]
    /// First and last tracking day with time on the project.
    public var firstDay: DateInterval?
    public var lastDay: DateInterval?

    public init(
        projectName: String?,
        organization: String?,
        total: TimeInterval,
        byActivity: [ActivityType: TimeInterval],
        meetingCount: Int,
        days: [ProjectDayTotal],
        firstDay: DateInterval?,
        lastDay: DateInterval?
    ) {
        self.projectName = projectName
        self.organization = organization
        self.total = total
        self.byActivity = byActivity
        self.meetingCount = meetingCount
        self.days = days
        self.firstDay = firstDay
        self.lastDay = lastDay
    }

    /// Stable identity; work without a project uses ``TimeModelLabels/noProject``.
    public var id: String { projectName ?? TimeModelLabels.noProject }
    /// Project name or "(no project)".
    public var displayName: String { projectName ?? TimeModelLabels.noProject }
    /// Time of one activity type (0 if none).
    public func time(for activity: ActivityType) -> TimeInterval { byActivity[activity] ?? 0 }
    /// Activities with time, sorted by time descending (ties: declaration order of ``ActivityType``).
    public var activities: [ActivityTime] { InsightsBuilder.sortedActivities(byActivity) }
    /// Days with time on the project.
    public var activeDayCount: Int { days.filter { $0.total > 0 }.count }
}

/// Comparison with the previous period of the same length.
///
/// All values compare **averages per work day** (over the averaged work days, see
/// ``PeriodInsights/averagedWorkDayCount``), so a running week can be compared with a complete one.
public struct PeriodComparison: Sendable, Equatable, Codable {
    /// Work days of the previous period.
    public var previousWorkDayCount: Int
    /// Both periods have at least three averaged work days – only then do sentences use the comparison.
    public var isReliable: Bool
    public var previousAverageWorkPerWorkDay: TimeInterval
    public var previousAverageDistractionPerWorkDay: TimeInterval
    /// Same scale as ``PeriodInsights/averageWorkStart``.
    public var previousAverageWorkStart: Double?
    public var previousAverageWorkEnd: Double?
    public var previousAverageFocusSessionsPerWorkDay: Double
    /// Relative change of the average work time per work day (0.12 = 12% more); `nil` if the previous value is 0.
    public var workTimeChange: Double?
    /// Relative change of the average distraction time per work day; `nil` if the previous value is 0.
    public var distractionTimeChange: Double?
    /// Difference of the average work start in minutes (negative = earlier), wrapped to -720 ... 720.
    public var averageStartDeltaMinutes: Double?
    /// Difference of the average work end in minutes (negative = earlier).
    public var averageEndDeltaMinutes: Double?
    /// Focus sessions per work day, current minus previous.
    public var focusSessionsDelta: Double

    public init(
        previousWorkDayCount: Int,
        isReliable: Bool,
        previousAverageWorkPerWorkDay: TimeInterval,
        previousAverageDistractionPerWorkDay: TimeInterval,
        previousAverageWorkStart: Double?,
        previousAverageWorkEnd: Double?,
        previousAverageFocusSessionsPerWorkDay: Double,
        workTimeChange: Double?,
        distractionTimeChange: Double?,
        averageStartDeltaMinutes: Double?,
        averageEndDeltaMinutes: Double?,
        focusSessionsDelta: Double
    ) {
        self.previousWorkDayCount = previousWorkDayCount
        self.isReliable = isReliable
        self.previousAverageWorkPerWorkDay = previousAverageWorkPerWorkDay
        self.previousAverageDistractionPerWorkDay = previousAverageDistractionPerWorkDay
        self.previousAverageWorkStart = previousAverageWorkStart
        self.previousAverageWorkEnd = previousAverageWorkEnd
        self.previousAverageFocusSessionsPerWorkDay = previousAverageFocusSessionsPerWorkDay
        self.workTimeChange = workTimeChange
        self.distractionTimeChange = distractionTimeChange
        self.averageStartDeltaMinutes = averageStartDeltaMinutes
        self.averageEndDeltaMinutes = averageEndDeltaMinutes
        self.focusSessionsDelta = focusSessionsDelta
    }
}

/// One automatically computed sentence ("insight") for the History screen.
public struct Insight: Sendable, Equatable, Hashable, Codable, Identifiable {
    public enum Tone: String, Sendable, Codable, CaseIterable {
        case positive
        case neutral
        case attention
        /// About distraction (shown in the distraction color).
        case distraction
    }

    /// Stable key of the insight kind ("bestHours", "workStart", "longestFocus", "topDistraction", "meetings",
    /// "workTrend", "distractionTrend", "strongestDay", "focusSessions").
    public var id: String
    /// SF Symbol name.
    public var systemImage: String
    /// Short German sentence in du-form.
    public var text: String
    public var tone: Tone

    public init(id: String, systemImage: String, text: String, tone: Tone) {
        self.id = id
        self.systemImage = systemImage
        self.text = text
        self.tone = tone
    }
}

/// Kind of period, only used for wording ("than the previous week", "on Tuesday" …).
public enum InsightsPeriod: String, Sendable, Equatable, Codable, CaseIterable {
    case day
    case week
    case month
    /// Any other range (e.g. last 30 days).
    case custom
}

// MARK: - Period

/// Everything the History / Projects screens show for one period.
///
/// Averages ("per workday", hourly profile, focus per day) use the *complete* work days only, so a running day
/// does not pull them down; if the period has no complete work day yet (e.g. only today), they use the running
/// day. Totals always include every day.
public struct PeriodInsights: Sendable, Equatable, Codable {
    /// From the first day's start to the last day's end; `nil` without days.
    public var range: DateInterval?
    /// One entry per tracking day, sorted.
    public var days: [DayStats]
    /// Days with a work start.
    public var workDayCount: Int
    /// Work days the averages are based on (complete work days, or all work days if none is complete).
    public var averagedWorkDayCount: Int
    public var totals: PeriodTotals
    /// Work + meeting per averaged work day.
    public var averageWorkPerWorkDay: TimeInterval
    /// Distraction time per averaged work day.
    public var averageDistractionPerWorkDay: TimeInterval
    /// Typical work start ("Ø Arbeitsbeginn") over all work days: the median of the starts as wall-clock minutes
    /// on the scale of ``DayStats/workStartMinute`` (with a 03:00 boundary: 180 ..< 1620; a value ≥ 1440 is
    /// after midnight). Taken in the order of the tracking day, so it always lies between the earliest and the
    /// latest start, and a rare evening session does not shift it.
    public var averageWorkStart: Double?
    /// Typical work end over the complete work days (median), same scale.
    public var averageWorkEnd: Double?
    /// 24 values: average work + meeting minutes per clock hour (index 0 = 0:00–1:00) per averaged work day.
    public var hourlyWork: [Double]
    /// The strongest contiguous 2–3 h window of ``hourlyWork``.
    public var bestHours: HourWindow?
    public var focus: FocusStats
    /// Sorted by time, descending.
    public var distractionSources: [DistractionSource]
    /// Work + meeting per project, sorted by total descending (projects first, "(no project)" last on ties).
    public var projectTotals: [ProjectStats]
    /// Organizations of the projects, sorted by time descending (for the filter).
    public var organizations: [String]
    /// `nil` when either period has no work day.
    public var comparison: PeriodComparison?
    /// 0–5 sentences, most interesting first. Only data-backed sentences, so fewer with little data.
    public var insights: [Insight]

    /// An empty period.
    public init() {
        range = nil
        days = []
        workDayCount = 0
        averagedWorkDayCount = 0
        totals = PeriodTotals()
        averageWorkPerWorkDay = 0
        averageDistractionPerWorkDay = 0
        averageWorkStart = nil
        averageWorkEnd = nil
        hourlyWork = Array(repeating: 0, count: 24)
        bestHours = nil
        focus = FocusStats()
        distractionSources = []
        projectTotals = []
        organizations = []
        comparison = nil
        insights = []
    }

    /// No day of the period has work.
    public var isEmpty: Bool { workDayCount == 0 }

    /// Projects of one organization; `nil` = all.
    public func projects(organization: String?) -> [ProjectStats] {
        guard let organization else { return projectTotals }
        return projectTotals.filter { $0.organization == organization }
    }
}
