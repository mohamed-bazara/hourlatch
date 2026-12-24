import Foundation
import TrackerCore

/// One node of the "Where the Time Went" tree of "Today" (docs/11): area → project → activity → topic.
public struct TimeTreeNode: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable, Hashable {
        /// `nil` = "Unassigned".
        case area(Int64?)
        /// `nil` = time in the area without project.
        case project(String?)
        case activity(ActivityType)
        case topic(String)
    }

    public var kind: Kind
    public var time: TimeInterval
    /// Share of the parent's time (top level: share of the whole tree), 0…1.
    public var share: Double
    /// Children, most time first (catch-alls "Unassigned" / "No Project" last). Topics are limited.
    public var children: [TimeTreeNode]
    /// Path from the root, unique in one tree (stable for disclosure state).
    public var id: String

    public init(kind: Kind, time: TimeInterval, share: Double, children: [TimeTreeNode] = [], id: String) {
        self.kind = kind
        self.time = time
        self.share = share
        self.children = children
        self.id = id
    }
}

/// Active time of one area in one period.
public struct AreaTime: Sendable, Equatable, Identifiable {
    /// `nil` = "Unassigned".
    public var areaID: Int64?
    public var time: TimeInterval

    public init(areaID: Int64?, time: TimeInterval) {
        self.areaID = areaID
        self.time = time
    }

    public var id: Int64 { areaID ?? -1 }
}

/// Active time of one area on one tracking day (stacked bars of "Week").
public struct DayAreaTime: Sendable, Equatable, Identifiable {
    /// Start of the tracking day.
    public var day: Date
    public var areaID: Int64?
    public var time: TimeInterval

    public init(day: Date, areaID: Int64?, time: TimeInterval) {
        self.day = day
        self.areaID = areaID
        self.time = time
    }

    public var id: String { "\(day.timeIntervalSince1970)-\(areaID ?? -1)" }
}

/// Time of one permanent topic, with the area and project it mostly belongs to.
public struct TopicTime: Sendable, Equatable, Identifiable {
    public var topic: String
    public var time: TimeInterval
    public var areaID: Int64?
    public var projectName: String?

    public init(topic: String, time: TimeInterval, areaID: Int64?, projectName: String?) {
        self.topic = topic
        self.time = time
        self.areaID = areaID
        self.projectName = projectName
    }

    public var id: String { AreaOverview.fold(topic) }
}

// MARK: - Rollups

extension AreaOverview {
    /// The tree area → project → activity → topic over the entries in `range` (all with `nil`).
    /// - Parameter topicLimit: Topics per activity (most time first); the rest stays in the activity's time.
    public func tree(in range: DateInterval? = nil, topicLimit: Int = 4) -> [TimeTreeNode] {
        let entries = entries(in: range)
        let total = entries.reduce(0) { $0 + $1.time }
        guard total > 0 else { return [] }

        let byArea = Dictionary(grouping: entries, by: \.areaID)
        let areaNodes = byArea.map { areaID, areaEntries -> TimeTreeNode in
            let areaTime = areaEntries.reduce(0) { $0 + $1.time }
            let areaPath = "a\(areaID.map(String.init) ?? "-")"
            let byProject = Dictionary(grouping: areaEntries) { $0.projectName.map(Self.fold) }
            let projectNodes = byProject.map { _, projectEntries -> TimeTreeNode in
                let projectTime = projectEntries.reduce(0) { $0 + $1.time }
                let name = projectEntries.first?.projectName
                let projectPath = "\(areaPath)/p\(name.map(Self.fold) ?? "-")"
                let byActivity = Dictionary(grouping: projectEntries, by: \.activity)
                let activityNodes = byActivity.map { activity, activityEntries -> TimeTreeNode in
                    let activityTime = activityEntries.reduce(0) { $0 + $1.time }
                    let activityPath = "\(projectPath)/t\(activity.rawValue)"
                    let topics = Self.topicTally(activityEntries).prefix(topicLimit).map { topic in
                        TimeTreeNode(
                            kind: .topic(topic.display), time: topic.time, share: topic.time / activityTime,
                            id: "\(activityPath)/\(Self.fold(topic.display))"
                        )
                    }
                    return TimeTreeNode(
                        kind: .activity(activity), time: activityTime, share: activityTime / projectTime,
                        children: topics, id: activityPath
                    )
                }
                return TimeTreeNode(
                    kind: .project(name), time: projectTime, share: projectTime / areaTime,
                    children: activityNodes.sorted(by: Self.nodeOrder), id: projectPath
                )
            }
            return TimeTreeNode(
                kind: .area(areaID), time: areaTime, share: areaTime / total,
                children: projectNodes.sorted(by: Self.nodeOrder), id: areaPath
            )
        }
        return areaNodes.sorted(by: Self.nodeOrder)
    }

    /// Time per area in `range`, most first, "Unassigned" last. Areas without time are left out.
    public func areaTimes(in range: DateInterval? = nil) -> [AreaTime] {
        var tally: [Int64?: TimeInterval] = [:]
        for entry in entries(in: range) { tally[entry.areaID, default: 0] += entry.time }
        return tally.filter { $0.value > 0 }
            .map { AreaTime(areaID: $0.key, time: $0.value) }
            .sorted { lhs, rhs in
                if (lhs.areaID == nil) != (rhs.areaID == nil) { return rhs.areaID == nil }
                return lhs.time != rhs.time ? lhs.time > rhs.time : (lhs.areaID ?? 0) < (rhs.areaID ?? 0)
            }
    }

    /// A short list of area times (menu bar): rows of at least `minimumTime`, at most `limit` of them. "Nicht
    /// zugeordnet" is never crowded out – with unassigned time the largest `limit - 1` named areas are kept and the
    /// unassigned row comes last, so the time that still needs training stays visible.
    public static func shortList(_ times: [AreaTime], limit: Int = 4, minimumTime: TimeInterval = 60) -> [AreaTime] {
        guard limit > 0 else { return [] }
        let shown = times.filter { $0.time >= minimumTime }
        let named = shown.filter { $0.areaID != nil }
        guard let unassigned = shown.first(where: { $0.areaID == nil }) else { return Array(named.prefix(limit)) }
        return Array(named.prefix(limit - 1)) + [unassigned]
    }

    /// Time per tracking day and area in `range`, ordered by day, then area time (largest first).
    public func dayAreaTimes(in range: DateInterval? = nil) -> [DayAreaTime] {
        struct Key: Hashable {
            var day: Date
            var areaID: Int64?
        }
        var tally: [Key: TimeInterval] = [:]
        for entry in entries(in: range) { tally[Key(day: entry.day, areaID: entry.areaID), default: 0] += entry.time }
        let order = Dictionary(uniqueKeysWithValues: areaTimes(in: range).enumerated().map { ($0.element.areaID, $0.offset) })
        return tally.filter { $0.value > 0 }
            .map { DayAreaTime(day: $0.key.day, areaID: $0.key.areaID, time: $0.value) }
            .sorted { lhs, rhs in
                if lhs.day != rhs.day { return lhs.day < rhs.day }
                return (order[lhs.areaID] ?? .max) < (order[rhs.areaID] ?? .max)
            }
    }

    /// Most time-consuming topics in `range` (case-insensitive), with their dominant area and project.
    public func topTopics(limit: Int = 8, in range: DateInterval? = nil) -> [TopicTime] {
        struct Tally {
            var display: String
            var time: TimeInterval = 0
            var areas: [Int64?: TimeInterval] = [:]
            var projects: [String?: TimeInterval] = [:]
        }
        var tally: [String: Tally] = [:]
        var order: [String] = []
        for entry in entries(in: range) {
            guard let topic = entry.topic?.trimmingCharacters(in: .whitespacesAndNewlines), !topic.isEmpty else { continue }
            let key = Self.fold(topic)
            if tally[key] == nil {
                tally[key] = Tally(display: topic)
                order.append(key)
            }
            tally[key]?.time += entry.time
            tally[key]?.areas[entry.areaID, default: 0] += entry.time
            tally[key]?.projects[entry.projectName, default: 0] += entry.time
        }
        return order.compactMap { tally[$0] }
            .map { item in
                TopicTime(
                    topic: item.display,
                    time: item.time,
                    areaID: item.areas.max { $0.value != $1.value ? $0.value < $1.value : ($0.key ?? 0) > ($1.key ?? 0) }?.key ?? nil,
                    projectName: item.projects.max { $0.value != $1.value ? $0.value < $1.value : ($0.key ?? "") > ($1.key ?? "") }?.key ?? nil
                )
            }
            .sorted { $0.time != $1.time ? $0.time > $1.time : $0.topic < $1.topic }
            .prefix(limit)
            .map { $0 }
    }

    /// Relative change from `previous` to `current` (0.12 = +12%), or nil when the previous value is too small
    /// for a meaningful percentage (under `minimum`).
    public static func change(from previous: TimeInterval, to current: TimeInterval, minimum: TimeInterval = 15 * 60) -> Double? {
        guard previous >= minimum else { return nil }
        return (current - previous) / previous
    }

    // MARK: Helpers

    private static func topicTally(_ entries: [Entry]) -> [(display: String, time: TimeInterval)] {
        var tally: [String: (display: String, time: TimeInterval)] = [:]
        for entry in entries {
            guard let topic = entry.topic?.trimmingCharacters(in: .whitespacesAndNewlines), !topic.isEmpty else { continue }
            let key = fold(topic)
            tally[key] = (tally[key]?.display ?? topic, (tally[key]?.time ?? 0) + entry.time)
        }
        return tally.values.sorted { $0.time != $1.time ? $0.time > $1.time : $0.display < $1.display }
    }

    /// Most time first; the catch-alls ("Unassigned", "No Project") last; ties by name.
    private static func nodeOrder(_ lhs: TimeTreeNode, _ rhs: TimeTreeNode) -> Bool {
        let leftCatchAll = isCatchAll(lhs.kind)
        if leftCatchAll != isCatchAll(rhs.kind) { return !leftCatchAll }
        return lhs.time != rhs.time ? lhs.time > rhs.time : lhs.id < rhs.id
    }

    private static func isCatchAll(_ kind: TimeTreeNode.Kind) -> Bool {
        switch kind {
        case .area(nil), .project(nil): true
        default: false
        }
    }
}
