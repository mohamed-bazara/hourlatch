import Foundation
import TrackerClassification
import TrackerCore
import TrackerIntelligence
import TrackerStorage
import TrackerSystem
import TrackerTimeModel

// MARK: - Day timelines and range summaries

extension TrackerEngine {
    /// Rebuilds today's timeline from the database (≈ a few ms for a busy day).
    func refreshToday(now: Date = Date()) {
        do {
            let timeline = try timeline(for: dayInterval(offset: 0, now: now), now: now)
            today = timeline
            todayRefreshedAt = now
        } catch {
            report(error)
        }
    }

    /// Interval at which the work time next to the menu bar symbol is brought up to date while capturing.
    static let menuBarRefreshInterval: TimeInterval = 60

    /// Called with every sample: rebuilds today's timeline about once a minute while the menu bar shows the
    /// work time (a few ms; no extra timer – it rides on the sampling loop that runs anyway).
    func refreshTodayForMenuBarIfDue(now: Date) {
        guard settings.showWorkTimeInMenuBar else { return }
        let age = now.timeIntervalSince(todayRefreshedAt)
        guard age >= Self.menuBarRefreshInterval || age < 0 else { return }
        refreshToday(now: now)
    }

    /// One tracking day's timeline, built off the main actor (days other than today).
    func loadTimeline(for day: DateInterval) async throws -> DayTimeline {
        let database = self.database
        let settings = self.settings
        let now = Date()
        return try await Task.detached(priority: .userInitiated) {
            try TrackerEngine.buildTimeline(database: database, settings: settings, day: day, now: now)
        }.value
    }

    /// Insights (History, Projects) for the tracking days overlapping `range`, compared with the days of
    /// `previous`. Timelines and statistics are built off the main actor. Cancelling the calling task stops
    /// the work after the current day (throws `CancellationError`), so a superseded load does not keep running.
    func periodInsights(
        range: DateInterval, previous: DateInterval?, period: InsightsPeriod, calendar: Calendar = .current
    ) async throws -> PeriodInsights {
        let database = self.database
        let settings = self.settings
        let now = Date()
        let work = Task.detached(priority: .userInitiated) {
            let current = try TrackerEngine.timelines(database: database, settings: settings, range: range, now: now)
            let before = try previous.map {
                try TrackerEngine.timelines(database: database, settings: settings, range: $0, now: now)
            } ?? []
            try Task.checkCancellation()
            return InsightsBuilder(calendar: calendar, period: period).build(current: current, previous: before)
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    /// Everything "Week" shows: insights plus area/project/topic time of the period and of the period before.
    /// One detached task builds each day's timeline once for both. Cancellable like ``periodInsights``.
    func periodReport(
        range: DateInterval, previous: DateInterval, period: InsightsPeriod, calendar: Calendar = .current
    ) async throws -> PeriodReport {
        let database = self.database
        let settings = self.settings
        let now = Date()
        let work = Task.detached(priority: .userInitiated) {
            let current = try TrackerEngine.timelines(database: database, settings: settings, range: range, now: now)
            let before = try TrackerEngine.timelines(database: database, settings: settings, range: previous, now: now)
            try Task.checkCancellation()
            let projects = try database.projects(includeArchived: true)
            let areas = try database.areas(includeArchived: true)
            return PeriodReport(
                insights: InsightsBuilder(calendar: calendar, period: period).build(current: current, previous: before),
                areas: AreaOverview(timelines: current, projects: projects, areas: areas),
                previousAreas: AreaOverview(timelines: before, projects: projects, areas: areas)
            )
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    /// The first tracking day with recorded data (for "Gesamt"), or nil without data. Off the main actor.
    func firstRecordedDay() async throws -> DateInterval? {
        let database = self.database
        let boundaryHour = settings.dayBoundaryHour
        return try await Task.detached(priority: .userInitiated) {
            try database.earliestSegmentStart().map { DayBoundary.interval(containing: $0, boundaryHour: boundaryHour) }
        }.value
    }

    /// Refreshes today's timeline once at every start of a tracking day, independent of sampling: while paused
    /// or with capturing switched off nothing else would, and the menu bar would keep showing yesterday's work
    /// time. One sleep per day (it also fires after the Mac slept through the boundary).
    func scheduleDayChangeRefresh() {
        dayChangeTask?.cancel()
        dayChangeTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let delay = self?.secondsUntilNextTrackingDay() else { return }
                try? await Task.sleep(for: .seconds(delay), tolerance: .seconds(30))
                guard !Task.isCancelled, let self else { return }
                // A sample of the running loop may have rolled the day over already; refreshing again is cheap.
                self.refreshToday()
                self.refreshReview()
            }
        }
    }

    /// Time until just after the start of the next tracking day.
    private func secondsUntilNextTrackingDay(now: Date = Date()) -> TimeInterval {
        let next = DayBoundary.interval(containing: now, boundaryHour: settings.dayBoundaryHour).end
        return max(1, next.timeIntervalSince(now) + 1)
    }

    /// Tracking day (`dayBoundaryHour` to `dayBoundaryHour`) `offset` days from today.
    func dayInterval(offset: Int, now: Date = Date()) -> DateInterval {
        let reference = Calendar.current.date(byAdding: .day, value: offset, to: now) ?? now
        return DayBoundary.interval(containing: reference, boundaryHour: settings.dayBoundaryHour)
    }

    func timeline(for day: DateInterval, now: Date = Date()) throws -> DayTimeline {
        try Self.buildTimeline(database: database, settings: settings, day: day, now: now)
    }

    /// Summary over the last `days` tracking days including today (built off the main actor).
    func rangeSummary(lastDays days: Int) async throws -> RangeSummary {
        let now = Date()
        let range = DateInterval(
            start: dayInterval(offset: -(max(1, days) - 1), now: now).start,
            end: dayInterval(offset: 0, now: now).end
        )
        let database = self.database
        let settings = self.settings
        return try await Task.detached(priority: .userInitiated) {
            let timelines = try TrackerEngine.timelines(database: database, settings: settings, range: range, now: now)
            return RangeSummaryBuilder().build(timelines)
        }.value
    }

    nonisolated static func buildTimeline(
        database: TrackerDatabase, settings: TrackerSettings, day: DateInterval, now: Date
    ) throws -> DayTimeline {
        let segments = try database.segments(from: day.start, to: day.end)
        let presence = try database.presence(from: day.start, to: day.end)
        // Areas decide work/private and distraction (docs/11); archived ones still count for old segments.
        let areas = try database.areas(includeArchived: true)
        let projects = try database.projects(includeArchived: true)
        return DayTimelineBuilder(settings: settings, areas: areas, projects: projects).build(day: day, segments: segments, presence: presence, now: now)
    }

    /// Timelines of all tracking days overlapping `range` that have started by `now`.
    /// Stops early with `CancellationError` when the current task is cancelled (checked before every day).
    nonisolated static func timelines(
        database: TrackerDatabase, settings: TrackerSettings, range: DateInterval, now: Date
    ) throws -> [DayTimeline] {
        try DayBoundary.days(overlapping: range, boundaryHour: settings.dayBoundaryHour)
            .filter { $0.start <= now }
            .map { day in
                try Task.checkCancellation()
                return try buildTimeline(database: database, settings: settings, day: day, now: now)
            }
    }
}

/// What "Week" shows for one period (``TrackerEngine/periodReport(range:previous:period:calendar:)``).
struct PeriodReport: Sendable, Equatable {
    var insights: PeriodInsights
    /// Area, project, activity and topic time of the period.
    var areas: AreaOverview
    /// The same for the period before (comparison).
    var previousAreas: AreaOverview
}
