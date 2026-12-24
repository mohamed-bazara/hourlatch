import Foundation
import TrackerCore

/// One evaluated tracking day: contiguous blocks with their final ``TimeState`` plus the summary.
public struct DayTimeline: Sendable, Equatable, Codable {
    /// The tracking day (boundary to boundary, see ``DayBoundary``).
    public var day: DateInterval
    /// End of the evaluated range: `min(day.end, now)`.
    public var evaluatedUntil: Date
    /// Non-overlapping, gap-free blocks covering `day.start ..< evaluatedUntil`, in order.
    public var blocks: [TimelineBlock]
    public var summary: DaySummary
    /// The area lane of the day (docs/11): active foreground and meeting time, adjacent stretches of the same
    /// area merged. Pause, absence and offline time are gaps. A work block can span several areas.
    public var areaSpans: [AreaSpan] = []

    public init(
        day: DateInterval, evaluatedUntil: Date, blocks: [TimelineBlock], summary: DaySummary, areaSpans: [AreaSpan] = []
    ) {
        self.day = day
        self.evaluatedUntil = evaluatedUntil
        self.blocks = blocks
        self.summary = summary
        self.areaSpans = areaSpans
    }

    /// True once the whole day lies in the past. Until then work end is provisional.
    public var isComplete: Bool { evaluatedUntil >= day.end }
}

/// A stretch of the day with one final state. The descriptive fields come from the underlying
/// segments; each one is the value with the most time inside the block.
public struct TimelineBlock: Sendable, Equatable, Codable, Identifiable {
    public var start: Date
    public var end: Date
    public var state: TimeState
    /// Dominant app (most time in the block).
    public var appName: String?
    public var bundleID: String?
    /// Dominant domain of the dominant app.
    public var domain: String?
    public var categoryID: String?
    /// Dominant project (non-nil projects only). For meetings: the meeting's project.
    public var projectName: String?
    public var organization: String?
    /// Dominant activity type, including meeting preparation / follow-up.
    public var activityType: ActivityType?
    /// Dominant area (`nil` = "Unassigned" or no foreground time).
    public var areaID: Int64?
    /// Database IDs of all segments overlapping the block, in time order.
    public var segmentIDs: [Int64]
    /// Time per app and domain inside the block, most time first (a block can span several apps or sites,
    /// e.g. two distraction sites visited back to back). Empty when the block has no segments.
    public var sources: [BlockSource]

    public init(
        start: Date,
        end: Date,
        state: TimeState,
        appName: String? = nil,
        bundleID: String? = nil,
        domain: String? = nil,
        categoryID: String? = nil,
        projectName: String? = nil,
        organization: String? = nil,
        activityType: ActivityType? = nil,
        areaID: Int64? = nil,
        segmentIDs: [Int64] = [],
        sources: [BlockSource] = []
    ) {
        self.start = start
        self.end = end
        self.state = state
        self.appName = appName
        self.bundleID = bundleID
        self.domain = domain
        self.categoryID = categoryID
        self.projectName = projectName
        self.organization = organization
        self.activityType = activityType
        self.areaID = areaID
        self.segmentIDs = segmentIDs
        self.sources = sources
    }

    public var id: Date { start }
    public var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }
}

/// A stretch of the day attributed to one area (the area lane of "Today").
public struct AreaSpan: Sendable, Equatable, Codable, Identifiable {
    public var start: Date
    public var end: Date
    /// `nil` = "Unassigned".
    public var areaID: Int64?
    /// Project with the most time in the stretch, if any.
    public var projectName: String?
    /// Activity with the most time in the stretch.
    public var activity: ActivityType?
    /// State with the most time in the stretch (the state lane shows the exact states).
    public var state: TimeState

    public init(start: Date, end: Date, areaID: Int64?, projectName: String? = nil, activity: ActivityType? = nil, state: TimeState) {
        self.start = start
        self.end = end
        self.areaID = areaID
        self.projectName = projectName
        self.activity = activity
        self.state = state
    }

    public var id: Date { start }
    public var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }
}

/// Foreground time of one app (and domain, for browsers) inside a ``TimelineBlock``.
public struct BlockSource: Sendable, Equatable, Codable {
    public var bundleID: String
    public var appName: String
    public var domain: String?
    public var time: TimeInterval

    public init(bundleID: String, appName: String, domain: String? = nil, time: TimeInterval) {
        self.bundleID = bundleID
        self.appName = appName
        self.domain = domain
        self.time = time
    }
}

/// Work time (work + meeting) of one project.
public struct ProjectTotal: Sendable, Equatable, Codable {
    /// `nil` = work without a project.
    public var projectName: String?
    public var organization: String?
    public var total: TimeInterval
    public var byActivity: [ActivityType: TimeInterval]

    public init(projectName: String?, organization: String?, total: TimeInterval, byActivity: [ActivityType: TimeInterval]) {
        self.projectName = projectName
        self.organization = organization
        self.total = total
        self.byActivity = byActivity
    }

    /// Time of one activity type (0 if none).
    public func time(for activity: ActivityType) -> TimeInterval { byActivity[activity] ?? 0 }
}

/// Active time of one area / project / activity / topic combination on one day.
public struct TimeAllocation: Sendable, Equatable, Hashable, Codable {
    /// `nil` = "Unassigned".
    public var areaID: Int64?
    /// `nil` = without project.
    public var projectName: String?
    public var activity: ActivityType
    /// The permanent sanitized topic of the segment, if any.
    public var topic: String?
    public var time: TimeInterval

    public init(areaID: Int64?, projectName: String?, activity: ActivityType, topic: String?, time: TimeInterval) {
        self.areaID = areaID
        self.projectName = projectName
        self.activity = activity
        self.topic = topic
        self.time = time
    }
}

/// Foreground time of one app.
public struct AppTotal: Sendable, Equatable, Codable {
    public var bundleID: String
    public var appName: String
    public var total: TimeInterval

    public init(bundleID: String, appName: String, total: TimeInterval) {
        self.bundleID = bundleID
        self.appName = appName
        self.total = total
    }
}

/// Foreground time of one registrable domain.
public struct DomainTotal: Sendable, Equatable, Codable {
    public var domain: String
    public var total: TimeInterval

    public init(domain: String, total: TimeInterval) {
        self.domain = domain
        self.total = total
    }
}

/// Key figures of one tracking day.
///
/// `categoryTotals`, `appTotals` and `domainTotals` count *active* foreground time (an app was in front and the
/// time was not absence), during the whole day including free time. `projectTotals` count work + meeting time only.
public struct DaySummary: Sendable, Equatable, Codable {
    /// First segment start of the day ("Mac opened").
    public var computerFirstActive: Date?
    /// Last segment end of the day.
    public var computerLastActive: Date?
    /// Start of the first work/meeting streak of at least `workdayStartMinimumWork`.
    public var workStart: Date?
    /// End of the last work/meeting streak; everything after it is free time.
    public var workEnd: Date?
    /// Time per final state.
    public var durations: [TimeState: TimeInterval]
    /// Work + meeting time between work start and end.
    public var totalWork: TimeInterval
    public var distractionCount: Int
    public var distractionTime: TimeInterval
    public var pauseCount: Int
    public var pauseTime: TimeInterval
    public var awayCount: Int
    public var awayTime: TimeInterval
    public var meetingCount: Int
    /// Longest uninterrupted work block.
    public var longestFocus: TimeInterval
    /// App changes inside work blocks.
    public var contextSwitches: Int
    /// Sorted by total, descending.
    public var projectTotals: [ProjectTotal]
    /// Category ID → active foreground time.
    public var categoryTotals: [String: TimeInterval]
    /// Sorted by total, descending.
    public var appTotals: [AppTotal]
    /// Sorted by total, descending.
    public var domainTotals: [DomainTotal]
    /// Active time per area, project, activity and topic (docs/11): every foreground activity and meeting,
    /// private and distracting time included. Sorted by time, descending.
    public var allocations: [TimeAllocation] = []

    public init(
        computerFirstActive: Date? = nil,
        computerLastActive: Date? = nil,
        workStart: Date? = nil,
        workEnd: Date? = nil,
        durations: [TimeState: TimeInterval] = [:],
        totalWork: TimeInterval = 0,
        distractionCount: Int = 0,
        distractionTime: TimeInterval = 0,
        pauseCount: Int = 0,
        pauseTime: TimeInterval = 0,
        awayCount: Int = 0,
        awayTime: TimeInterval = 0,
        meetingCount: Int = 0,
        longestFocus: TimeInterval = 0,
        contextSwitches: Int = 0,
        projectTotals: [ProjectTotal] = [],
        categoryTotals: [String: TimeInterval] = [:],
        appTotals: [AppTotal] = [],
        domainTotals: [DomainTotal] = []
    ) {
        self.computerFirstActive = computerFirstActive
        self.computerLastActive = computerLastActive
        self.workStart = workStart
        self.workEnd = workEnd
        self.durations = durations
        self.totalWork = totalWork
        self.distractionCount = distractionCount
        self.distractionTime = distractionTime
        self.pauseCount = pauseCount
        self.pauseTime = pauseTime
        self.awayCount = awayCount
        self.awayTime = awayTime
        self.meetingCount = meetingCount
        self.longestFocus = longestFocus
        self.contextSwitches = contextSwitches
        self.projectTotals = projectTotals
        self.categoryTotals = categoryTotals
        self.appTotals = appTotals
        self.domainTotals = domainTotals
    }

    /// A day without any data.
    public static let empty = DaySummary()

    /// Time spent in one state (0 if none).
    public func duration(of state: TimeState) -> TimeInterval { durations[state] ?? 0 }
}
