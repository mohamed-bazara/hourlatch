import Foundation
import TrackerCore

/// Active time per area and project over a range of days, for "Areas & Projects" (docs/11).
///
/// Built from the ``DaySummary/allocations`` of day timelines. Time counts for the segment's area (moving a
/// project moves its segments in storage); without (known) segment area for the project's area, unless that
/// area is archived (new time of an archived area's projects is "Unassigned"). Unknown (deleted) areas and
/// projects fall back to "Unassigned" / no project.
public struct AreaOverview: Sendable, Equatable {
    /// One allocation on one day, area already resolved.
    public struct Entry: Sendable, Equatable {
        public var day: Date
        public var areaID: Int64?
        public var projectName: String?
        public var activity: ActivityType
        public var topic: String?
        public var time: TimeInterval
    }

    public private(set) var entries: [Entry]
    /// Number of meetings per project name (meeting blocks attributed to the project).
    public private(set) var meetingCounts: [String: Int]
    /// Entries per folded project name and per area, built once (every list row asks for its own totals).
    private var entriesByProject: [String: [Entry]]
    private var entriesByArea: [Int64?: [Entry]]
    private var meetingsByProject: [String: Int]

    public init(entries: [Entry] = [], meetingCounts: [String: Int] = [:]) {
        self.entries = entries
        self.meetingCounts = meetingCounts
        var byProject: [String: [Entry]] = [:]
        var byArea: [Int64?: [Entry]] = [:]
        for entry in entries {
            if let name = entry.projectName { byProject[Self.fold(name), default: []].append(entry) }
            byArea[entry.areaID, default: []].append(entry)
        }
        self.entriesByProject = byProject
        self.entriesByArea = byArea
        self.meetingsByProject = meetingCounts.reduce(into: [:]) { $0[Self.fold($1.key), default: 0] += $1.value }
    }

    public static func == (lhs: AreaOverview, rhs: AreaOverview) -> Bool {
        lhs.entries == rhs.entries && lhs.meetingCounts == rhs.meetingCounts
    }

    /// Combines day timelines. `projects` should include archived ones (their time stays visible).
    public init(timelines: [DayTimeline], projects: [Project], areas: [Area]) {
        let resolver = AreaResolver(projects: projects, areas: areas)
        var entries: [Entry] = []
        var meetings: [String: Int] = [:]
        for timeline in timelines {
            for allocation in timeline.summary.allocations {
                entries.append(Entry(
                    day: timeline.day.start,
                    areaID: resolver.area(segmentArea: allocation.areaID, projectName: allocation.projectName),
                    projectName: resolver.canonicalName(allocation.projectName),
                    activity: allocation.activity,
                    topic: allocation.topic,
                    time: allocation.time
                ))
            }
            for block in timeline.blocks where block.state == .meeting {
                guard let name = resolver.canonicalName(block.projectName) else { continue }
                meetings[name, default: 0] += 1
            }
        }
        self.init(entries: entries, meetingCounts: meetings)
    }

    // MARK: - Queries

    /// Entries on days within `range` (all with `nil`).
    public func entries(in range: DateInterval?) -> [Entry] {
        guard let range else { return entries }
        return entries.filter { $0.day >= range.start && $0.day < range.end }
    }

    /// Total time of an area (`nil` = "Unassigned").
    public func time(area: Int64?, in range: DateInterval? = nil) -> TimeInterval {
        Self.filter(entriesByArea[area] ?? [], in: range).reduce(0) { $0 + $1.time }
    }

    /// Total time of a project (by name, case-insensitive).
    public func time(project: String, in range: DateInterval? = nil) -> TimeInterval {
        projectEntries(project, in: range).reduce(0) { $0 + $1.time }
    }

    /// Time per project of one area, largest first; `nil` name = time in the area without project.
    public func projectTimes(area: Int64?, in range: DateInterval? = nil) -> [(name: String?, time: TimeInterval)] {
        var tally: [String?: TimeInterval] = [:]
        for entry in Self.filter(entriesByArea[area] ?? [], in: range) {
            tally[entry.projectName, default: 0] += entry.time
        }
        return tally.map { (name: $0.key, time: $0.value) }
            .sorted { $0.time != $1.time ? $0.time > $1.time : ($0.name ?? "") < ($1.name ?? "") }
    }

    /// Time per activity of a project, largest first.
    public func activities(project: String, in range: DateInterval? = nil) -> [ActivityTime] {
        var tally: [ActivityType: TimeInterval] = [:]
        for entry in projectEntries(project, in: range) { tally[entry.activity, default: 0] += entry.time }
        return tally.map { ActivityTime(activity: $0.key, time: $0.value) }
            .sorted { $0.time != $1.time ? $0.time > $1.time : $0.activity.rawValue < $1.activity.rawValue }
    }

    /// Most frequent topics of a project by time, largest first (at most `limit`).
    public func topics(project: String, limit: Int = 8, in range: DateInterval? = nil) -> [(topic: String, time: TimeInterval)] {
        var tally: [String: (display: String, time: TimeInterval)] = [:]
        for entry in projectEntries(project, in: range) {
            guard let topic = entry.topic?.trimmingCharacters(in: .whitespacesAndNewlines), !topic.isEmpty else { continue }
            let key = Self.fold(topic)
            tally[key] = (tally[key]?.display ?? topic, (tally[key]?.time ?? 0) + entry.time)
        }
        return tally.values.map { (topic: $0.display, time: $0.time) }
            .sorted { $0.time != $1.time ? $0.time > $1.time : $0.topic < $1.topic }
            .prefix(limit)
            .map { $0 }
    }

    /// Time of a project per week (weeks start per `calendar`), oldest first; weeks without time are included
    /// between the first and last week of `range` (or of the data).
    public func weeks(project: String, calendar: Calendar, in range: DateInterval? = nil) -> [(week: Date, time: TimeInterval)] {
        var tally: [Date: TimeInterval] = [:]
        for entry in projectEntries(project, in: range) {
            guard let week = calendar.dateInterval(of: .weekOfYear, for: entry.day)?.start else { continue }
            tally[week, default: 0] += entry.time
        }
        let first = range.flatMap { calendar.dateInterval(of: .weekOfYear, for: $0.start)?.start } ?? tally.keys.min()
        let last = range.flatMap { calendar.dateInterval(of: .weekOfYear, for: $0.end.addingTimeInterval(-1))?.start }
            ?? tally.keys.max()
        guard var week = first, let last else { return [] }
        var result: [(week: Date, time: TimeInterval)] = []
        while week <= last {
            result.append((week: week, time: tally[week] ?? 0))
            guard let next = calendar.date(byAdding: .weekOfYear, value: 1, to: week) else { break }
            week = next
        }
        return result
    }

    /// Number of meetings of a project.
    public func meetingCount(project: String) -> Int {
        meetingsByProject[Self.fold(project)] ?? 0
    }

    /// Days with time for a project (first, last), or nil.
    public func span(project: String) -> (first: Date, last: Date)? {
        let days = projectEntries(project, in: nil).map(\.day)
        guard let first = days.min(), let last = days.max() else { return nil }
        return (first, last)
    }

    private func projectEntries(_ project: String, in range: DateInterval?) -> [Entry] {
        Self.filter(entriesByProject[Self.fold(project)] ?? [], in: range)
    }

    private static func filter(_ entries: [Entry], in range: DateInterval?) -> [Entry] {
        guard let range else { return entries }
        return entries.filter { $0.day >= range.start && $0.day < range.end }
    }

    static func fold(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }
}

/// Which area a piece of time counts for (docs/11), shared by ``AreaOverview`` and the area lane of "Today".
///
/// The segment's area first (the time model uses it); the project's area only when the segment has none (or an unknown one), and only while
/// that area is active. Unknown (deleted) areas and projects fall back to "Unassigned" / no project.
public struct AreaResolver: Sendable {
    private let known: Set<Int64>
    private var projectAreas: [String: Int64?] = [:]
    private var canonicalNames: [String: String] = [:]
    private var catchAlls: Set<String> = []

    /// `projects` and `areas` should include archived ones.
    public init(projects: [Project], areas: [Area]) {
        known = Set(areas.compactMap(\.id))
        let active = Set(areas.filter { !$0.isArchived }.compactMap(\.id))
        for project in projects {
            let key = AreaOverview.fold(project.name)
            canonicalNames[key] = project.name
            if project.isCatchAll { catchAlls.insert(key) }
            projectAreas[key] = project.areaID.flatMap { active.contains($0) ? $0 : nil }
        }
    }

    /// The area of time with this segment area and project (`nil` = "Unassigned").
    public func area(segmentArea: Int64?, projectName: String?) -> Int64? {
        if let segmentArea, known.contains(segmentArea) { return segmentArea }
        guard let key = projectName.map(AreaOverview.fold), let projectArea = projectAreas[key] else { return nil }
        return projectArea
    }

    /// Project name for the user: every area's catch-all project is "Other" (``Project/displayName``).
    public func displayName(_ projectName: String?) -> String? {
        projectName.map { catchAlls.contains(AreaOverview.fold($0)) ? Project.catchAllName : $0 }
    }

    /// The project's current spelling, or nil for unknown (deleted) projects.
    public func canonicalName(_ projectName: String?) -> String? {
        projectName.flatMap { canonicalNames[AreaOverview.fold($0)] }
    }
}

