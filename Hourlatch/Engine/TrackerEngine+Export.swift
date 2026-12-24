import Foundation
import TrackerClassification
import TrackerCore
import TrackerIntelligence
import TrackerStorage
import TrackerSystem
import TrackerTimeModel

// MARK: - CSV export (long-term data only; details are never exported, topics only in their permanent form)

extension TrackerEngine {
    /// Builds one CSV for the tracking days from `firstDay` to `lastDay` (calendar dates, inclusive).
    func exportCSV(_ kind: ExportKind, from firstDay: Date, to lastDay: Date) async throws -> String {
        let settings = self.settings
        let database = self.database
        let now = Date()
        let first = DayBoundary.interval(forCalendarDayOf: min(firstDay, lastDay), boundaryHour: settings.dayBoundaryHour)
        let last = DayBoundary.interval(forCalendarDayOf: max(firstDay, lastDay), boundaryHour: settings.dayBoundaryHour)
        let range = DateInterval(start: first.start, end: max(first.start, last.end))
        return try await Task.detached(priority: .userInitiated) {
            try TrackerEngine.csv(kind, database: database, settings: settings, range: range, now: now)
        }.value
    }

    nonisolated static func csv(
        _ kind: ExportKind, database: TrackerDatabase, settings: TrackerSettings, range: DateInterval, now: Date
    ) throws -> String {
        let areas = try database.areas(includeArchived: true)
        let projects = try database.projects(includeArchived: true)
        let naming = CSVExporter.Naming(areas: areas, projects: projects)
        switch kind {
        case .segments:
            let segments = try database.segments(from: range.start, to: range.end)
            return CSVExporter.segmentsCSV(segments, naming: naming)
        case .timeline:
            let timelines = try timelines(database: database, settings: settings, range: range, now: now)
            return CSVExporter.timelineCSV(timelines, naming: naming)
        case .daySummaries:
            return CSVExporter.daySummariesCSV(try timelines(database: database, settings: settings, range: range, now: now))
        case .projectTotals:
            let timelines = try timelines(database: database, settings: settings, range: range, now: now)
            let overview = AreaOverview(timelines: timelines, projects: projects, areas: areas)
            return CSVExporter.projectSummaryCSV(overview, areas: areas, projects: projects)
        }
    }

    /// Suggested file name, e.g. "zeiten-timeline-2026-10-01_2026-10-20.csv".
    nonisolated static func exportFileName(_ kind: ExportKind, from firstDay: Date, to lastDay: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let first = formatter.string(from: min(firstDay, lastDay))
        let last = formatter.string(from: max(firstDay, lastDay))
        let span = first == last ? first : "\(first)_\(last)"
        return "hourlatch-\(kind.fileStem)-\(span).csv"
    }
}
