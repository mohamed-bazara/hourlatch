import Foundation
import TrackerCore

/// Computes ``PeriodInsights`` from built ``DayTimeline``s – locally and deterministically, without AI.
///
/// Build every day of the period with ``DayTimelineBuilder`` first (as for ``RangeSummaryBuilder``), plus the
/// days of the previous period of the same length for the comparison.
public struct InsightsBuilder: Sendable {
    /// Calendar for clock hours, weekdays and dates (time zone).
    public var calendar: Calendar
    /// Only used for wording ("than the previous week", "on Tuesday").
    public var period: InsightsPeriod
    /// Minimum length of a focus session.
    public var focusMinimum: TimeInterval
    /// Maximum number of sentences.
    public var maximumInsights: Int

    public init(
        calendar: Calendar = .current,
        period: InsightsPeriod = .week,
        focusMinimum: TimeInterval = DayTimeline.defaultFocusMinimum,
        maximumInsights: Int = 5
    ) {
        self.calendar = calendar
        self.period = period
        self.focusMinimum = focusMinimum
        self.maximumInsights = maximumInsights
    }

    /// Evaluates `current`, compares it with `previous` and writes the sentences.
    /// Duplicate days (same start) are counted once (the later entry wins).
    public func build(current: [DayTimeline], previous: [DayTimeline] = []) -> PeriodInsights {
        var result = aggregate(current)
        let before = aggregate(previous)
        result.comparison = compare(result, with: before)
        result.insights = makeInsights(result, previous: before)
        return result
    }

    // MARK: - Aggregation

    /// Everything except comparison and sentences.
    func aggregate(_ timelines: [DayTimeline]) -> PeriodInsights {
        var byStart: [Date: DayTimeline] = [:]
        for timeline in timelines { byStart[timeline.day.start] = timeline }
        let timelines = byStart.values.sorted { $0.day.start < $1.day.start }
        guard let first = timelines.first, let last = timelines.last else { return PeriodInsights() }

        var result = PeriodInsights()
        result.range = DateInterval(start: first.day.start, end: max(first.day.start, last.day.end))
        result.days = timelines.map { DayStats(timeline: $0, calendar: calendar, focusMinimum: focusMinimum) }

        let workDays = result.days.filter(\.isWorkDay)
        let completeWorkDays = workDays.filter(\.isComplete)
        let averaged = completeWorkDays.isEmpty ? workDays : completeWorkDays
        let averagedStarts = Set(averaged.map(\.day.start))
        result.workDayCount = workDays.count
        result.averagedWorkDayCount = averaged.count

        result.totals = totals(result.days)
        if !averaged.isEmpty {
            let count = Double(averaged.count)
            result.averageWorkPerWorkDay = averaged.reduce(0) { $0 + $1.totalWork } / count
            result.averageDistractionPerWorkDay = averaged.reduce(0) { $0 + $1.distraction } / count
        }

        // Typical start and end on the tracking-day scale the values already use (e.g. 03:00 ..< 03:00 next
        // morning): a late-evening start counts as late, not as an early morning, and a rare outlier does not
        // move the value away from every real day.
        result.averageWorkStart = InsightsClock.dayScaleMedian(workDays.compactMap(\.workStartMinute))
        result.averageWorkEnd = InsightsClock.dayScaleMedian(completeWorkDays.compactMap(\.workEndMinute))

        var hours = [Double](repeating: 0, count: 24)
        for timeline in timelines where averagedStarts.contains(timeline.day.start) {
            for block in timeline.blocks where block.state == .work || block.state == .meeting {
                InsightsClock.addHourly(from: block.start, to: block.end, into: &hours, calendar: calendar)
            }
        }
        if !averaged.isEmpty { hours = hours.map { $0 / Double(averaged.count) } }
        result.hourlyWork = hours
        result.bestHours = InsightsClock.bestWindow(hours)

        result.focus = focus(result.days, averaged: averaged)
        result.distractionSources = distractionSources(timelines)
        result.projectTotals = projects(timelines)
        result.organizations = organizations(result.projectTotals)
        return result
    }

    private func totals(_ days: [DayStats]) -> PeriodTotals {
        var totals = PeriodTotals()
        for day in days {
            totals.work += day.work
            totals.meeting += day.meeting
            totals.distraction += day.distraction
            totals.pause += day.pause
            totals.away += day.away
            totals.personal += day.personal
            totals.totalWork += day.totalWork
            totals.distractionCount += day.distractionCount
            totals.pauseCount += day.pauseCount
            totals.meetingCount += day.meetingCount
            totals.contextSwitches += day.contextSwitches
            totals.focusSessionCount += day.focusSessionCount
            totals.focusTime += day.focusTime
        }
        return totals
    }

    private func focus(_ days: [DayStats], averaged: [DayStats]) -> FocusStats {
        var focus = FocusStats()
        for day in days {
            if day.longestFocus > focus.longest {
                focus.longest = day.longestFocus
                focus.longestInterval = day.longestFocusInterval
                focus.longestDay = day.day
            }
            focus.sessionCount += day.focusSessionCount
            focus.sessionTime += day.focusTime
        }
        if !averaged.isEmpty {
            focus.averageSessionsPerWorkDay = Double(averaged.reduce(0) { $0 + $1.focusSessionCount }) / Double(averaged.count)
        }
        return focus
    }

    /// Distraction time per domain (else app), from the apps and sites inside each distraction block – so two
    /// sites visited back to back in one block both count. A source counts once per block it appears in.
    private func distractionSources(_ timelines: [DayTimeline]) -> [DistractionSource] {
        var sources: [String: DistractionSource] = [:]
        func add(key: String, label: String, appName: String?, bundleID: String?, domain: String?, time: TimeInterval) {
            if var source = sources[key] {
                source.time += time
                source.count += 1
                if source.appName == nil { source.appName = appName }
                if source.bundleID == nil { source.bundleID = bundleID }
                sources[key] = source
            } else {
                sources[key] = DistractionSource(
                    id: key, label: label, appName: appName, bundleID: bundleID, domain: domain, time: time, count: 1
                )
            }
        }
        for block in timelines.flatMap(\.blocks) where block.state == .distraction && block.duration > 0 {
            guard !block.sources.isEmpty else {
                // Blocks without segment details: the whole block goes to its dominant app/domain.
                add(
                    key: block.domain ?? block.bundleID ?? block.appName ?? "",
                    label: block.domain ?? block.appName ?? "Unknown",
                    appName: block.appName, bundleID: block.bundleID, domain: block.domain, time: block.duration
                )
                continue
            }
            // Per source (domain, else app) inside the block. Time without a segment (absorbed gaps) goes to the
            // largest source, so the sources add up to the block's distraction time.
            var perKey: [(key: String, source: BlockSource, time: TimeInterval)] = []
            for source in block.sources {
                let key = source.domain ?? source.bundleID
                if let index = perKey.firstIndex(where: { $0.key == key }) {
                    perKey[index].time += source.time
                } else {
                    perKey.append((key, source, source.time))
                }
            }
            let rest = block.duration - perKey.reduce(0) { $0 + $1.time }
            if rest > 0, let largest = perKey.indices.max(by: { perKey[$0].time < perKey[$1].time }) {
                perKey[largest].time += rest
            }
            for entry in perKey where entry.time > 0 {
                add(
                    key: entry.key, label: entry.source.domain ?? entry.source.appName,
                    appName: entry.source.appName, bundleID: entry.source.bundleID, domain: entry.source.domain,
                    time: entry.time
                )
            }
        }
        return sources.values.sorted { lhs, rhs in
            if lhs.time != rhs.time { return lhs.time > rhs.time }
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.label < rhs.label
        }
    }

    private struct ProjectKey: Hashable { var name: String? }

    private func projects(_ timelines: [DayTimeline]) -> [ProjectStats] {
        var accumulator = TotalsAccumulator()
        var perDay: [ProjectKey: [Date: ProjectTotal]] = [:]
        var meetings: [ProjectKey: Int] = [:]
        for timeline in timelines {
            for total in timeline.summary.projectTotals where total.total > 0 {
                accumulator.add(total)
                perDay[ProjectKey(name: total.projectName), default: [:]][timeline.day.start] = total
            }
            for block in timeline.blocks where block.state == .meeting && block.duration > 0 {
                meetings[ProjectKey(name: block.projectName), default: 0] += 1
            }
        }
        return accumulator.projectTotals.map { total in
            let key = ProjectKey(name: total.projectName)
            let days = timelines.map { timeline in
                let entry = perDay[key]?[timeline.day.start]
                return ProjectDayTotal(day: timeline.day, total: entry?.total ?? 0, byActivity: entry?.byActivity ?? [:])
            }
            let active = days.filter { $0.total > 0 }
            return ProjectStats(
                projectName: total.projectName,
                organization: total.organization,
                total: total.total,
                byActivity: total.byActivity,
                meetingCount: meetings[key] ?? 0,
                days: days,
                firstDay: active.first?.day,
                lastDay: active.last?.day
            )
        }
    }

    private func organizations(_ projects: [ProjectStats]) -> [String] {
        var times: [String: TimeInterval] = [:]
        for project in projects {
            if let organization = project.organization { times[organization, default: 0] += project.total }
        }
        return times.keys.sorted { lhs, rhs in
            let left = times[lhs] ?? 0
            let right = times[rhs] ?? 0
            return left != right ? left > right : lhs < rhs
        }
    }

    /// Activities with time, sorted by time descending (ties: declaration order).
    static func sortedActivities(_ byActivity: [ActivityType: TimeInterval]) -> [ActivityTime] {
        ActivityType.allCases.enumerated()
            .compactMap { index, activity -> (Int, ActivityTime)? in
                guard let time = byActivity[activity], time > 0 else { return nil }
                return (index, ActivityTime(activity: activity, time: time))
            }
            .sorted { lhs, rhs in
                lhs.1.time != rhs.1.time ? lhs.1.time > rhs.1.time : lhs.0 < rhs.0
            }
            .map(\.1)
    }

    // MARK: - Comparison

    func compare(_ current: PeriodInsights, with previous: PeriodInsights) -> PeriodComparison? {
        guard current.workDayCount > 0, previous.workDayCount > 0 else { return nil }
        func change(_ now: Double, _ before: Double) -> Double? {
            before > 0 ? now / before - 1 : nil
        }
        func delta(_ now: Double?, _ before: Double?) -> Double? {
            guard let now, let before else { return nil }
            return InsightsClock.difference(now, before)
        }
        return PeriodComparison(
            previousWorkDayCount: previous.workDayCount,
            isReliable: current.averagedWorkDayCount >= Self.patternMinimumDays
                && previous.averagedWorkDayCount >= Self.patternMinimumDays,
            previousAverageWorkPerWorkDay: previous.averageWorkPerWorkDay,
            previousAverageDistractionPerWorkDay: previous.averageDistractionPerWorkDay,
            previousAverageWorkStart: previous.averageWorkStart,
            previousAverageWorkEnd: previous.averageWorkEnd,
            previousAverageFocusSessionsPerWorkDay: previous.focus.averageSessionsPerWorkDay,
            workTimeChange: change(current.averageWorkPerWorkDay, previous.averageWorkPerWorkDay),
            distractionTimeChange: change(current.averageDistractionPerWorkDay, previous.averageDistractionPerWorkDay),
            averageStartDeltaMinutes: delta(current.averageWorkStart, previous.averageWorkStart),
            averageEndDeltaMinutes: delta(current.averageWorkEnd, previous.averageWorkEnd),
            focusSessionsDelta: current.focus.averageSessionsPerWorkDay - previous.focus.averageSessionsPerWorkDay
        )
    }

    /// Work days needed before a pattern (best hours, average start …) or a comparison is put into words.
    static let patternMinimumDays = 3
}
