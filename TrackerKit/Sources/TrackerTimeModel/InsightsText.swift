import Foundation
import TrackerCore

// The "Insights" sentences of the History screen (docs/10 section 5).
//
// Candidates in order of interest; the first `maximumInsights` that are backed by the data are used.
// Patterns (strongest time, avg. work start, strongest day, focus sessions per day) need at least
// `patternMinimumDays` work days, comparisons that many in both periods. Plain facts (longest focus, top
// distraction, meetings) only need enough time to be worth a sentence.
extension InsightsBuilder {
    /// Minimum average minutes per hour for "Your strongest time".
    static let bestHoursMinimum = 20.0
    /// Minimum time of the top source for "Top distraction".
    static let distractionSourceMinimum: TimeInterval = 5 * 60
    /// Minimum meeting time for the meeting sentence.
    static let meetingMinimum: TimeInterval = 30 * 60
    /// Start shifts below this count as "unchanged" (minutes).
    static let startShiftMinimum = 5.0
    /// Work time changes below this count as "unchanged".
    static let workChangeMinimum = 0.05
    /// Distraction changes below this are not mentioned.
    static let distractionChangeMinimum = 0.15
    /// Minimum previous distraction per work day for a distraction trend.
    static let distractionTrendBase: TimeInterval = 5 * 60

    func makeInsights(_ current: PeriodInsights, previous: PeriodInsights) -> [Insight] {
        guard current.workDayCount > 0 else { return [] }
        let reliable = current.comparison?.isReliable == true
        let candidates: [() -> Insight?] = [
            { bestHoursInsight(current) },
            { workStartInsight(current, reliable: reliable) },
            { longestFocusInsight(current) },
            { topDistractionInsight(current) },
            { meetingsInsight(current) },
            { workTrendInsight(current, reliable: reliable) },
            { distractionTrendInsight(current, previous: previous, reliable: reliable) },
            { strongestDayInsight(current) },
            { focusSessionsInsight(current) },
        ]
        var result: [Insight] = []
        for candidate in candidates where result.count < maximumInsights {
            if let insight = candidate() { result.append(insight) }
        }
        return result
    }

    // MARK: - Patterns

    private func bestHoursInsight(_ current: PeriodInsights) -> Insight? {
        guard current.averagedWorkDayCount >= Self.patternMinimumDays,
              let window = current.bestHours,
              window.averageMinutesPerHour >= Self.bestHoursMinimum
        else { return nil }
        return Insight(
            id: "bestHours", systemImage: "sun.max",
            text: "Your strongest time: \(InsightsFormat.hourRange(window))", tone: .positive
        )
    }

    private func workStartInsight(_ current: PeriodInsights, reliable: Bool) -> Insight? {
        guard current.workDayCount >= Self.patternMinimumDays, let start = current.averageWorkStart else { return nil }
        var text = "Avg. work start \(InsightsFormat.clock(minutes: start))"
        if reliable, let delta = current.comparison?.averageStartDeltaMinutes {
            if abs(delta) < Self.startShiftMinimum {
                text += " – same as \(previousPeriodPhrase)"
            } else {
                let direction = delta < 0 ? "earlier" : "later"
                text += " – \(InsightsFormat.duration(delta * 60)) \(direction) than \(previousPeriodPhrase)"
            }
        }
        return Insight(id: "workStart", systemImage: "sunrise", text: text, tone: .neutral)
    }

    private func strongestDayInsight(_ current: PeriodInsights) -> Insight? {
        // The same days as the averages: complete work days, or all work days if none is complete yet.
        let complete = current.days.filter { $0.isWorkDay && $0.isComplete }
        let workDays = complete.isEmpty ? current.days.filter(\.isWorkDay) : complete
        guard workDays.count >= Self.patternMinimumDays else { return nil }

        var groups: [Int: [DayStats]] = [:]
        for day in workDays { groups[calendar.component(.weekday, from: day.day.start), default: []].append(day) }
        let repeated = groups.values.contains { $0.count > 1 }

        // Several weeks: the weekday with the highest average – only among weekdays with at least two samples,
        // and only if at least three weekdays have that many (else one repeated weekday would always win).
        let averages = groups.compactMap { weekday, days -> (weekday: Int, average: TimeInterval, date: Date)? in
            guard days.count > 1, let first = days.first else { return nil }
            return (weekday, days.reduce(0) { $0 + $1.totalWork } / Double(days.count), first.day.start)
        }
        if period != .week, repeated, averages.count >= Self.patternMinimumDays,
           let best = averages.max(by: { $0.average != $1.average ? $0.average < $1.average : $0.weekday > $1.weekday }),
           best.average > 0 {
            return Insight(
                id: "strongestDay", systemImage: "calendar",
                text: "Strongest weekday: \(InsightsFormat.weekdayName(of: best.date, calendar: calendar)) (avg. \(InsightsFormat.duration(best.average)))",
                tone: .positive
            )
        }
        // Single days: the day with the most work.
        guard let best = workDays.max(by: { $0.totalWork < $1.totalWork }), best.totalWork > 0 else { return nil }
        return Insight(
            id: "strongestDay", systemImage: "calendar",
            text: "Strongest day: \(dayPhrase(best.day.start)) (\(InsightsFormat.duration(best.totalWork)))",
            tone: .positive
        )
    }

    private func focusSessionsInsight(_ current: PeriodInsights) -> Insight? {
        guard current.averagedWorkDayCount >= Self.patternMinimumDays, current.focus.sessionCount > 0 else { return nil }
        let average = current.focus.averageSessionsPerWorkDay
        let noun = InsightsFormat.decimal(average) == "1" ? "focus session" : "focus sessions"
        return Insight(
            id: "focusSessions", systemImage: "scope",
            text: "Avg. \(InsightsFormat.decimal(average)) \(noun) of \(InsightsFormat.duration(focusMinimum)) or more per workday",
            tone: .neutral
        )
    }

    // MARK: - Facts

    private func longestFocusInsight(_ current: PeriodInsights) -> Insight? {
        let focus = current.focus
        guard focus.longest >= focusMinimum, focus.longest > 0, let interval = focus.longestInterval else { return nil }
        var text = "Longest focus session: \(InsightsFormat.duration(focus.longest))"
        if period == .day {
            text += " (\(InsightsFormat.clock(interval.start, calendar: calendar))–\(InsightsFormat.clock(interval.end, calendar: calendar)))"
        } else {
            text += " on \(dayPhrase(focus.longestDay?.start ?? interval.start))"
        }
        return Insight(id: "longestFocus", systemImage: "target", text: text, tone: .positive)
    }

    private func topDistractionInsight(_ current: PeriodInsights) -> Insight? {
        guard let top = current.distractionSources.first, top.time >= Self.distractionSourceMinimum else { return nil }
        return Insight(
            id: "topDistraction", systemImage: "exclamationmark.bubble",
            text: "Top distraction: \(top.label) (\(InsightsFormat.duration(top.time)), \(InsightsFormat.count(top.count)))",
            tone: .distraction
        )
    }

    private func meetingsInsight(_ current: PeriodInsights) -> Insight? {
        guard current.totals.meeting >= Self.meetingMinimum else { return nil }
        let preparation = current.projectTotals.reduce(0) { $0 + $1.time(for: .meetingPrep) }
        let followUp = current.projectTotals.reduce(0) { $0 + $1.time(for: .meetingFollowUp) }
        var text = "Meetings: \(InsightsFormat.duration(current.totals.meeting))"
        let minute: TimeInterval = 60
        switch (preparation >= minute, followUp >= minute) {
        case (true, true):
            text += ", plus \(InsightsFormat.duration(preparation + followUp)) of prep and follow-up"
        case (true, false):
            text += ", plus \(InsightsFormat.duration(preparation)) of prep"
        case (false, true):
            text += ", plus \(InsightsFormat.duration(followUp)) of follow-up"
        case (false, false):
            break
        }
        return Insight(id: "meetings", systemImage: "person.2", text: text, tone: .neutral)
    }

    // MARK: - Comparisons

    private func workTrendInsight(_ current: PeriodInsights, reliable: Bool) -> Insight? {
        guard reliable, let change = current.comparison?.workTimeChange else { return nil }
        var text = "Avg. \(InsightsFormat.duration(current.averageWorkPerWorkDay)) of work per workday"
        if abs(change) < Self.workChangeMinimum {
            text += " – about the same as \(previousPeriodPhrase)"
        } else {
            text += " – \(InsightsFormat.percent(change)) \(change > 0 ? "more" : "less") than \(previousPeriodPhrase)"
        }
        return Insight(id: "workTrend", systemImage: "chart.bar", text: text, tone: .neutral)
    }

    private func distractionTrendInsight(_ current: PeriodInsights, previous: PeriodInsights, reliable: Bool) -> Insight? {
        guard reliable,
              previous.averageDistractionPerWorkDay >= Self.distractionTrendBase,
              let change = current.comparison?.distractionTimeChange,
              abs(change) >= Self.distractionChangeMinimum
        else { return nil }
        let less = change < 0
        return Insight(
            id: "distractionTrend",
            systemImage: less ? "arrow.down.right" : "arrow.up.right",
            text: "\(InsightsFormat.percent(change)) \(less ? "less" : "more") distraction than \(previousPeriodPhrase)",
            tone: less ? .positive : .distraction
        )
    }

    // MARK: - Wording

    /// "the previous week", "the previous month" … (used after "than" / "as").
    var previousPeriodPhrase: String {
        switch period {
        case .day: "the day before"
        case .week: "the previous week"
        case .month: "the previous month"
        case .custom: "the period before"
        }
    }

    /// "Tuesday" within a week, else "Tuesday, 14 Oct".
    func dayPhrase(_ date: Date) -> String {
        let weekday = InsightsFormat.weekdayName(of: date, calendar: calendar)
        return period == .week ? weekday : "\(weekday), \(InsightsFormat.dayMonth(date, calendar: calendar))"
    }
}
