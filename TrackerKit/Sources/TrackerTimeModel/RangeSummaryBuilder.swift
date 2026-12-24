import Foundation
import TrackerCore

/// Key figures of several tracking days (a week, a month …).
public struct RangeSummary: Sendable, Equatable, Codable {
    /// One row per day.
    public struct Day: Sendable, Equatable, Codable {
        public var day: DateInterval
        public var summary: DaySummary

        public init(day: DateInterval, summary: DaySummary) {
            self.day = day
            self.summary = summary
        }
    }

    /// From the first day's start to the last day's end; `nil` without days.
    public var range: DateInterval?
    /// Per-day rows, sorted by day.
    public var days: [Day]
    /// Days with a work start.
    public var workDayCount: Int
    public var totalWork: TimeInterval
    /// `totalWork / workDayCount` (0 without work days).
    public var averageWorkPerWorkDay: TimeInterval
    public var durations: [TimeState: TimeInterval]
    public var distractionCount: Int
    public var distractionTime: TimeInterval
    public var pauseCount: Int
    public var pauseTime: TimeInterval
    public var awayCount: Int
    public var awayTime: TimeInterval
    public var meetingCount: Int
    /// Longest work block of any day.
    public var longestFocus: TimeInterval
    public var contextSwitches: Int
    /// Sorted by total, descending.
    public var projectTotals: [ProjectTotal]
    public var categoryTotals: [String: TimeInterval]
    /// Sorted by total, descending.
    public var appTotals: [AppTotal]
    /// Sorted by total, descending.
    public var domainTotals: [DomainTotal]

    public init(
        range: DateInterval? = nil,
        days: [Day] = [],
        workDayCount: Int = 0,
        totalWork: TimeInterval = 0,
        averageWorkPerWorkDay: TimeInterval = 0,
        durations: [TimeState: TimeInterval] = [:],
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
        self.range = range
        self.days = days
        self.workDayCount = workDayCount
        self.totalWork = totalWork
        self.averageWorkPerWorkDay = averageWorkPerWorkDay
        self.durations = durations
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

    /// Time spent in one state over the range (0 if none).
    public func duration(of state: TimeState) -> TimeInterval { durations[state] ?? 0 }
}

/// Aggregates ``DayTimeline``s into a ``RangeSummary``. Build each day with ``DayTimelineBuilder`` first
/// (e.g. for every day of ``DayBoundary/days(overlapping:boundaryHour:calendar:)``).
public struct RangeSummaryBuilder: Sendable {
    public init() {}

    /// Sums up the given days. Duplicate days (same start) are counted once (the later entry wins).
    public func build(_ timelines: [DayTimeline]) -> RangeSummary {
        var byStart: [Date: DayTimeline] = [:]
        for timeline in timelines { byStart[timeline.day.start] = timeline }
        let days = byStart.values.sorted { $0.day.start < $1.day.start }
        guard let first = days.first, let last = days.last else { return RangeSummary() }

        var result = RangeSummary(
            range: DateInterval(start: first.day.start, end: max(first.day.start, last.day.end)),
            days: days.map { RangeSummary.Day(day: $0.day, summary: $0.summary) }
        )
        var totals = TotalsAccumulator()
        for summary in days.map(\.summary) {
            if summary.workStart != nil { result.workDayCount += 1 }
            result.totalWork += summary.totalWork
            for (state, time) in summary.durations { result.durations[state, default: 0] += time }
            result.distractionCount += summary.distractionCount
            result.distractionTime += summary.distractionTime
            result.pauseCount += summary.pauseCount
            result.pauseTime += summary.pauseTime
            result.awayCount += summary.awayCount
            result.awayTime += summary.awayTime
            result.meetingCount += summary.meetingCount
            result.longestFocus = max(result.longestFocus, summary.longestFocus)
            result.contextSwitches += summary.contextSwitches
            summary.projectTotals.forEach { totals.add($0) }
            summary.appTotals.forEach { totals.add($0) }
            summary.domainTotals.forEach { totals.add($0) }
            for (category, time) in summary.categoryTotals { totals.addCategory(category, time) }
        }
        result.averageWorkPerWorkDay = result.workDayCount > 0 ? result.totalWork / Double(result.workDayCount) : 0
        result.projectTotals = totals.projectTotals
        result.categoryTotals = totals.categories
        result.appTotals = totals.appTotals
        result.domainTotals = totals.domainTotals
        return result
    }
}
