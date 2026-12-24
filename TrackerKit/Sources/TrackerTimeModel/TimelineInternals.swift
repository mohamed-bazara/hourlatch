import Foundation
import TrackerCore

// Internal building blocks of `DayTimelineBuilder` and `RangeSummaryBuilder`.

/// A half-open time span. Unlike `DateInterval` it never traps on bad data (end before start).
struct Span: Hashable, Sendable {
    var start: Date
    var end: Date

    var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }

    func clipped(to window: Span) -> Span? {
        let clippedStart = max(start, window.start)
        let clippedEnd = min(end, window.end)
        return clippedEnd > clippedStart ? Span(start: clippedStart, end: clippedEnd) : nil
    }

    func overlaps(_ other: Span) -> Bool {
        start < other.end && other.start < end
    }

    /// The parts of `self` not covered by `holes` (holes must be sorted by start).
    func subtracting(_ holes: [Span]) -> [Span] {
        var result: [Span] = []
        var cursor = start
        for hole in holes where hole.end > cursor && hole.start < end {
            if hole.start > cursor { result.append(Span(start: cursor, end: hole.start)) }
            cursor = max(cursor, hole.end)
            if cursor >= end { break }
        }
        if cursor < end { result.append(Span(start: cursor, end: end)) }
        return result
    }
}

/// Raw label of an elementary interval (step a of the algorithm).
enum RawLabel: Hashable, Sendable {
    case work
    case meeting
    case distracting
    case personal
    case away
    case locked
    case asleep
    case offline
    /// Manual `Classification.stateOverride`: used as-is, no thresholds.
    case fixed(TimeState)

    /// An app was in front and the time counts as activity (not absence).
    var isActivity: Bool {
        switch self {
        case .work, .meeting, .distracting, .personal, .fixed: true
        case .away, .locked, .asleep, .offline: false
        }
    }

    /// Counts for work start / work end.
    var isWorkLike: Bool {
        switch self {
        case .work, .meeting, .fixed(.work), .fixed(.meeting): true
        default: false
        }
    }

    /// Part of an absence group (step f).
    var isAbsence: Bool {
        switch self {
        case .away, .locked, .asleep, .offline: true
        default: false
        }
    }

    /// Locked screen, sleep or no data: the computer was not in use.
    var isLockLike: Bool {
        switch self {
        case .locked, .asleep, .offline: true
        default: false
        }
    }

    /// Mac off / asleep / tracker not running – stays `offline` outside the work phase.
    var isOfflineOutsideWork: Bool {
        switch self {
        case .offline, .asleep, .fixed(.offline): true
        default: false
        }
    }
}

/// Elementary interval: no segment or presence boundary inside.
struct Piece {
    var span: Span
    var label: RawLabel
    /// Index into the clipped segment array.
    var segment: Int?
}

/// Maximal sequence of pieces with the same label.
struct Run {
    var label: RawLabel
    var span: Span
    var pieces: Range<Int>
}

/// A piece after the final state is known, possibly split at meeting-preparation boundaries.
struct Slice {
    var span: Span
    var state: TimeState
    var rawLabel: RawLabel
    var segment: Int?
    /// The piece was a short distraction/private run that got absorbed into its neighbour.
    var absorbed: Bool
    var block: Int
    var projectName: String?
    var organization: String?
    var activityType: ActivityType?
    var areaID: Int64?

    /// Foreground time that counts for app/category/domain statistics.
    var isActiveForeground: Bool { segment != nil && rawLabel.isActivity }
}

/// Time per key with deterministic tie-breaking (first seen wins).
struct Tally<Key: Hashable> {
    private(set) var totals: [Key: TimeInterval] = [:]
    private var order: [Key] = []

    mutating func add(_ key: Key, _ duration: TimeInterval) {
        guard duration > 0 else { return }
        if totals[key] == nil { order.append(key) }
        totals[key, default: 0] += duration
    }

    var dominant: Key? { dominant(excluding: []) }

    func dominant(excluding excluded: Set<Key>) -> Key? {
        var best: Key?
        var bestTime = -1.0
        for key in order where (totals[key] ?? 0) > bestTime && !excluded.contains(key) {
            best = key
            bestTime = totals[key] ?? 0
        }
        return best
    }

    /// Keys sorted by time, descending (ties: first seen first).
    var sortedKeys: [Key] {
        order.enumerated()
            .sorted { lhs, rhs in
                let left = totals[lhs.element] ?? 0
                let right = totals[rhs.element] ?? 0
                return left != right ? left > right : lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}

/// Collects project, app, domain and category totals (shared by day and range summaries).
struct TotalsAccumulator {
    private struct ProjectKey: Hashable { var name: String? }

    private var projects = Tally<ProjectKey>()
    private var projectActivities: [ProjectKey: [ActivityType: TimeInterval]] = [:]
    private var projectOrganizations: [ProjectKey: Tally<String>] = [:]
    private var apps = Tally<String>()
    private var appNames: [String: String] = [:]
    private var domains = Tally<String>()
    private(set) var categories: [String: TimeInterval] = [:]

    mutating func addProjectTime(project: String?, organization: String?, activity: ActivityType, duration: TimeInterval) {
        guard duration > 0 else { return }
        let key = ProjectKey(name: project)
        projects.add(key, duration)
        projectActivities[key, default: [:]][activity, default: 0] += duration
        if let organization { projectOrganizations[key, default: Tally()].add(organization, duration) }
    }

    mutating func add(_ total: ProjectTotal) {
        let key = ProjectKey(name: total.projectName)
        projects.add(key, total.total)
        for (activity, time) in total.byActivity { projectActivities[key, default: [:]][activity, default: 0] += time }
        if let organization = total.organization { projectOrganizations[key, default: Tally()].add(organization, total.total) }
    }

    mutating func addForeground(bundleID: String, appName: String, domain: String?, categoryID: String, duration: TimeInterval) {
        guard duration > 0 else { return }
        apps.add(bundleID, duration)
        if appNames[bundleID] == nil { appNames[bundleID] = appName }
        if let domain { domains.add(domain, duration) }
        categories[categoryID, default: 0] += duration
    }

    mutating func add(_ app: AppTotal) {
        apps.add(app.bundleID, app.total)
        if appNames[app.bundleID] == nil { appNames[app.bundleID] = app.appName }
    }

    mutating func add(_ domain: DomainTotal) { domains.add(domain.domain, domain.total) }

    private struct AllocationKey: Hashable {
        var areaID: Int64?
        var projectName: String?
        var activity: ActivityType
        var topic: String?
    }

    private var allocationTally = Tally<AllocationKey>()

    mutating func addAllocation(_ allocation: TimeAllocation) {
        guard allocation.time > 0 else { return }
        let key = AllocationKey(
            areaID: allocation.areaID, projectName: allocation.projectName, activity: allocation.activity, topic: allocation.topic
        )
        allocationTally.add(key, allocation.time)
    }

    /// Allocations by time, descending.
    var allocations: [TimeAllocation] {
        allocationTally.sortedKeys.map { key in
            TimeAllocation(
                areaID: key.areaID, projectName: key.projectName, activity: key.activity, topic: key.topic,
                time: allocationTally.totals[key] ?? 0
            )
        }
    }

    mutating func addCategory(_ id: String, _ duration: TimeInterval) { categories[id, default: 0] += duration }

    var projectTotals: [ProjectTotal] {
        let keys = projects.sortedKeys.sorted { lhs, rhs in
            let left = projects.totals[lhs] ?? 0
            let right = projects.totals[rhs] ?? 0
            if left != right { return left > right }
            switch (lhs.name, rhs.name) {
            case let (l?, r?): return l.localizedStandardCompare(r) == .orderedAscending
            case (.some, nil): return true
            default: return false
            }
        }
        return keys.map { key in
            ProjectTotal(
                projectName: key.name,
                organization: projectOrganizations[key]?.dominant,
                total: projects.totals[key] ?? 0,
                byActivity: projectActivities[key] ?? [:]
            )
        }
    }

    var appTotals: [AppTotal] {
        apps.sortedKeys.map { AppTotal(bundleID: $0, appName: appNames[$0] ?? $0, total: apps.totals[$0] ?? 0) }
    }

    var domainTotals: [DomainTotal] {
        domains.sortedKeys.map { DomainTotal(domain: $0, total: domains.totals[$0] ?? 0) }
    }
}
