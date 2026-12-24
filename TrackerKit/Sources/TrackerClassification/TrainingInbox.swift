import Foundation
import TrackerCore

/// One entry of the training inbox ("Train"): all uncertain segments of the same context in the period.
public struct TrainingGroup: Sendable, Equatable, Identifiable {
    /// Stable for the same app + domain + permanent topic.
    public var id: String
    public var bundleID: String
    public var appName: String
    public var domain: String?
    /// The permanent, sanitized topic (never a window title).
    public var topic: String?
    public var segmentIDs: [Int64]
    /// Time inside the period.
    public var total: TimeInterval
    public var start: Date
    public var end: Date
    /// The classification with the most time in the group (what the app currently thinks).
    public var guess: Classification
    /// The longest segment (input for the rule learner).
    public var representative: ActivitySegment

    public var title: String { topic ?? domain ?? appName }
}

/// Groups plus progress of one period.
public struct TrainingSummary: Sendable, Equatable {
    /// Sorted by time, most first.
    public var groups: [TrainingGroup]
    /// All recorded time in the period, without privacy zones.
    public var totalTime: TimeInterval
    /// Time in the listed groups (left to train).
    public var uncertainTime: TimeInterval

    public init(groups: [TrainingGroup] = [], totalTime: TimeInterval = 0, uncertainTime: TimeInterval = 0) {
        self.groups = groups
        self.totalTime = totalTime
        self.uncertainTime = uncertainTime
    }

    /// Share of the period's time that is assigned with certainty (1 without recorded time).
    public var certainFraction: Double {
        guard totalTime > 0 else { return 1 }
        return min(1, max(0, (totalTime - uncertainTime) / totalTime))
    }
}

/// The training inbox (docs/11, "Anlernen"): uncertain time grouped by context, biggest lever first.
///
/// Uncertain = not reviewed and not a privacy zone, and without area, or decided only by a built-in rule or the
/// fallback, or with a confidence below ``Classification/llmEscalationThreshold``. Privacy zones are neither listed
/// nor counted (they are decided by the user and must not show up, not even as a total).
public enum TrainingInbox {
    /// Groups with less time are not listed (the time model absorbs them into the surrounding activity).
    public static let minimumGroupDuration: TimeInterval = 30

    public static func isUncertain(_ segment: ActivitySegment) -> Bool {
        let classification = segment.classification
        guard !segment.reviewed, !classification.isPrivacyZone else { return false }
        return classification.areaID == nil
            || classification.source == .fallback
            || classification.source == .builtInRule
            || classification.confidence < Classification.llmEscalationThreshold
    }

    /// Grouping key: app + domain + permanent topic.
    public static func key(for segment: ActivitySegment) -> String {
        let topic = segment.classification.topic?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return [segment.bundleID, segment.domain ?? "", topic.lowercased()].joined(separator: "\u{1F}")
    }

    /// Groups and progress of the segments overlapping `range` (durations are clipped to it).
    public static func summary(
        of segments: [ActivitySegment],
        in range: DateInterval,
        minimumDuration: TimeInterval = minimumGroupDuration
    ) -> TrainingSummary {
        var total: TimeInterval = 0
        var order: [String] = []
        var groups: [String: TrainingGroup] = [:]
        var guessTime: [String: [String: (Classification, TimeInterval)]] = [:]
        var longest: [String: TimeInterval] = [:]

        for segment in segments {
            guard !segment.classification.isPrivacyZone else { continue }
            let start = max(segment.start, range.start)
            let end = min(segment.end, range.end)
            let duration = max(0, end.timeIntervalSince(start))
            guard duration > 0 else { continue }
            total += duration
            guard isUncertain(segment), let id = segment.id else { continue }

            let key = key(for: segment)
            let topic = segment.classification.topic.flatMap { $0.isEmpty ? nil : $0 }
            if var group = groups[key] {
                group.segmentIDs.append(id)
                group.total += duration
                group.start = min(group.start, start)
                group.end = max(group.end, end)
                if group.topic == nil { group.topic = topic }
                if duration > longest[key, default: 0] {
                    longest[key] = duration
                    group.representative = segment
                }
                groups[key] = group
            } else {
                order.append(key)
                longest[key] = duration
                groups[key] = TrainingGroup(
                    id: key, bundleID: segment.bundleID, appName: segment.appName, domain: segment.domain, topic: topic,
                    segmentIDs: [id], total: duration, start: start, end: end,
                    guess: segment.classification, representative: segment
                )
            }
            let guessKey = guessKey(segment.classification)
            let previous = guessTime[key]?[guessKey]?.1 ?? 0
            guessTime[key, default: [:]][guessKey] = (segment.classification, previous + duration)
        }

        var listed: [TrainingGroup] = []
        for key in order {
            guard var group = groups[key], group.total >= minimumDuration else { continue }
            if let best = guessTime[key]?.values.max(by: { $0.1 < $1.1 }) {
                group.guess = best.0
            }
            listed.append(group)
        }
        listed.sort { $0.total != $1.total ? $0.total > $1.total : $0.start < $1.start }
        let uncertain = listed.reduce(0) { $0 + $1.total }
        return TrainingSummary(groups: listed, totalTime: total, uncertainTime: uncertain)
    }

    /// What counts as the same guess: area, project, category and activity.
    private static func guessKey(_ classification: Classification) -> String {
        [
            classification.areaID.map(String.init) ?? "",
            classification.projectName?.lowercased() ?? "",
            classification.categoryID,
            classification.activityType.rawValue,
            classification.scope.rawValue,
        ].joined(separator: "\u{1F}")
    }
}
