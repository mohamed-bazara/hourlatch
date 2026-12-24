import Foundation
import TrackerCore

// Short unassigned gaps inside the work on one project ("Time in between", docs/05-time-model.md).
extension DayTimelineBuilder {
    /// Confidence of a filled gap: certain enough for the training inbox to leave it alone.
    static let gapConfidence = 0.8

    /// Assigns unassigned time between two segments of the same project to that project: project – 3 min Finder –
    /// project is one stretch of work. The whole gap may last at most ``TrackerSettings/projectGapThreshold``.
    ///
    /// Only the evaluation changes, nothing is stored, so it applies to past days and follows later corrections.
    /// Filled are segments nobody decided about: no area, no project, not reviewed, not private or distracting, no
    /// privacy zone. Privacy zones and glances too short to count do not end the work on the project (and stay as they
    /// are); any other project, area or longer private use does. Projects of distracting areas fill nothing.
    ///
    /// `segments` must be sorted by start.
    public func fillingProjectGaps(_ segments: [ActivitySegment]) -> [ActivitySegment] {
        guard settings.projectGapThreshold > 0 else { return segments }
        var result = segments
        var anchor: (projectName: String, areaID: Int64, organization: String?, end: Date)?
        var gap: [Int] = []

        for (index, segment) in segments.enumerated() {
            let classification = segment.classification
            let projectName = classification.isPrivacyZone ? nil : classification.projectName
            if let current = anchor, projectName == current.projectName, classification.areaID == current.areaID {
                if segment.start.timeIntervalSince(current.end) <= settings.projectGapThreshold {
                    for member in gap {
                        result[member].classification.projectName = current.projectName
                        result[member].classification.areaID = current.areaID
                        result[member].classification.organization = current.organization
                        result[member].classification.source = .contextRule
                        result[member].classification.confidence = Self.gapConfidence
                        result[member].classification.needsReview = false
                    }
                }
                anchor?.end = max(current.end, segment.end)
                gap = []
            } else if isUndecided(segment) {
                if anchor != nil { gap.append(index) }
            } else if anchor != nil, classification.isPrivacyZone || isShortGlance(segment) {
                continue
            } else {
                gap = []
                anchor = nil
                if let projectName, let areaID = classification.areaID, let area = areas[areaID], area.productivity != .distracting {
                    anchor = (projectName, areaID, classification.organization, segment.end)
                }
            }
        }
        return result
    }

    private func isUndecided(_ segment: ActivitySegment) -> Bool {
        let classification = segment.classification
        return classification.areaID == nil && classification.projectName == nil
            && !segment.reviewed && classification.source != .manual
            && !classification.isPrivacyZone
            && Self.label(for: classification, areas: areas) == .work
    }

    /// Distraction or private use below its threshold: absorbed into the surrounding work anyway (step c).
    private func isShortGlance(_ segment: ActivitySegment) -> Bool {
        switch Self.label(for: segment.classification, areas: areas) {
        case .distracting: segment.duration <= settings.distractionThreshold
        case .personal: segment.duration <= settings.personalThreshold
        default: false
        }
    }
}
