import Foundation
import TrackerCore

/// CSV export of long-term data (RFC 4180, German headers).
///
/// Defaults suit German Excel: ";" as delimiter, UTF-8 with byte order mark, CRLF line endings.
/// Timestamps are ISO 8601 in local time with offset; durations are given as whole seconds and as minutes with
/// "." as decimal separator. Write the result with `Data(csv.utf8)`.
///
/// Privacy: exports never contain details (window titles, URLs, paths, OCR text) – only area, project, activity,
/// the permanent sanitized topic (at most 5 words, see ``TopicSanitizer/persistent(_:)``), app, bundle ID, domain,
/// category, organization, times and states. Privacy-zone segments never carry a topic.
public enum CSVExporter {
    public struct Options: Sendable, Equatable {
        /// Field separator. Must not be `"`, CR or LF.
        public var delimiter: Character
        /// Prefix the output with a UTF-8 byte order mark (Excel then detects UTF-8 / umlauts).
        public var includeBOM: Bool
        /// Time zone of timestamps and dates.
        public var timeZone: TimeZone
        public var lineEnding: String
        /// Prefix text cells that start with `=`, `+`, `-` or `@` with `'`, so spreadsheets do not run them as formulas.
        public var neutralizeFormulas: Bool

        public init(
            delimiter: Character = ";",
            includeBOM: Bool = true,
            timeZone: TimeZone = .current,
            lineEnding: String = "\r\n",
            neutralizeFormulas: Bool = true
        ) {
            self.delimiter = delimiter
            self.includeBOM = includeBOM
            self.timeZone = timeZone
            self.lineEnding = lineEnding
            self.neutralizeFormulas = neutralizeFormulas
        }
    }

    /// Area names for the export. Pass all areas and projects, archived ones included.
    public struct Naming: Sendable {
        private let resolver: AreaResolver
        private let byID: [Int64: Area]

        public init(areas: [Area] = [], projects: [Project] = []) {
            resolver = AreaResolver(projects: projects, areas: areas)
            byID = Dictionary(areas.compactMap { area in area.id.map { ($0, area) } }, uniquingKeysWith: { first, _ in first })
        }

        /// The area of a segment (its own area, else its project's area); nil = "Unassigned".
        public func area(segmentArea: Int64?, projectName: String?) -> Area? {
            resolver.area(segmentArea: segmentArea, projectName: projectName).flatMap { byID[$0] }
        }

        /// Project name as shown in the app (catch-all projects are "Other").
        public func project(_ name: String?) -> String? { resolver.displayName(name) }

        public func area(id: Int64?) -> Area? {
            id.flatMap { byID[$0] }
        }
    }

    /// Raw segments, long-term fields only (never `detail`; the topic only in its permanent, sanitized form).
    public static func segmentsCSV(
        _ segments: [ActivitySegment], naming: Naming = Naming(), options: Options = Options()
    ) -> String {
        var csv = CSVWriter(options: options)
        csv.header([
            "Start", "End", "Duration (s)", "Duration (min)", "Area", "Project", "Activity", "Topic",
            "App", "Bundle ID", "Domain", "Category", "Category ID", "Type", "Rating", "Organization",
            "Source", "Confidence", "Needs review", "Reviewed", "Privacy zone", "Manual state",
        ])
        for segment in segments.sorted(by: { $0.start < $1.start }) {
            let classification = segment.classification
            let area = naming.area(segmentArea: classification.areaID, projectName: classification.projectName)
            let topic = classification.isPrivacyZone ? nil : TopicSanitizer.persistent(classification.topic)
            csv.row(
                [csv.timestamp(segment.start), csv.timestamp(segment.end)]
                    + csv.duration(segment.duration)
                    + [
                        csv.text(area?.name ?? Area.unassignedName),
                        csv.text(naming.project(classification.projectName)),
                        csv.text(TimeModelLabels.name(of: classification.activityType)),
                        csv.text(topic),
                        csv.text(segment.appName),
                        csv.text(segment.bundleID),
                        csv.text(segment.domain),
                        csv.text(TimeModelLabels.categoryName(classification.categoryID)),
                        csv.text(classification.categoryID),
                        csv.text(TimeModelLabels.name(of: classification.scope)),
                        csv.text(TimeModelLabels.name(of: classification.productivity)),
                        csv.text(classification.organization),
                        csv.text(TimeModelLabels.name(of: classification.source)),
                        csv.decimal(classification.confidence),
                        csv.bool(classification.needsReview),
                        csv.bool(segment.reviewed),
                        csv.bool(classification.isPrivacyZone),
                        csv.text(classification.stateOverride.map(TimeModelLabels.name(of:))),
                    ]
            )
        }
        return csv.text
    }

    /// One row per timeline block of every day.
    public static func timelineCSV(
        _ timelines: [DayTimeline], naming: Naming = Naming(), options: Options = Options()
    ) -> String {
        var csv = CSVWriter(options: options)
        csv.header([
            "Day", "Start", "End", "Duration (s)", "Duration (min)", "State", "Area", "Project", "Activity",
            "App", "Bundle ID", "Domain", "Category", "Organization",
        ])
        for timeline in timelines.sorted(by: { $0.day.start < $1.day.start }) {
            for block in timeline.blocks {
                csv.row(
                    [csv.date(timeline.day.start), csv.timestamp(block.start), csv.timestamp(block.end)]
                        + csv.duration(block.duration)
                        + [
                            csv.text(TimeModelLabels.name(of: block.state)),
                            csv.text(areaName(of: block, naming: naming)),
                            csv.text(naming.project(block.projectName)),
                            csv.text(block.activityType.map(TimeModelLabels.name(of:))),
                            csv.text(block.appName),
                            csv.text(block.bundleID),
                            csv.text(block.domain),
                            csv.text(block.categoryID.map(TimeModelLabels.categoryName)),
                            csv.text(block.organization),
                        ]
                )
            }
        }
        return csv.text
    }

    /// One row per day with the key figures of its ``DaySummary``.
    public static func daySummariesCSV(_ timelines: [DayTimeline], options: Options = Options()) -> String {
        var csv = CSVWriter(options: options)
        var header = ["Day", "Mac active from", "Mac active until", "Work start", "Work end", "Work time (s)", "Work time (min)"]
        for state in TimeState.allCases {
            let name = TimeModelLabels.name(of: state)
            header += ["\(name) (s)", "\(name) (min)"]
        }
        header += [
            "Distractions (count)", "Breaks (count)", "Absences (count)", "Meetings (count)",
            "Longest focus (s)", "Longest focus (min)", "Context switches",
        ]
        csv.header(header)

        for timeline in timelines.sorted(by: { $0.day.start < $1.day.start }) {
            let summary = timeline.summary
            var cells = [
                csv.date(timeline.day.start),
                csv.timestamp(summary.computerFirstActive),
                csv.timestamp(summary.computerLastActive),
                csv.timestamp(summary.workStart),
                csv.timestamp(summary.workEnd),
            ]
            cells += csv.duration(summary.totalWork)
            for state in TimeState.allCases { cells += csv.duration(summary.duration(of: state)) }
            cells += [
                csv.integer(summary.distractionCount),
                csv.integer(summary.pauseCount),
                csv.integer(summary.awayCount),
                csv.integer(summary.meetingCount),
            ]
            cells += csv.duration(summary.longestFocus)
            cells.append(csv.integer(summary.contextSwitches))
            csv.row(cells)
        }
        return csv.text
    }

    /// Area of a timeline block: empty for absence, offline time and blocks without an app (idle pauses), else the
    /// block's area ("Unassigned" without one).
    static func areaName(of block: TimelineBlock, naming: Naming) -> String? {
        if block.state == .away || block.state == .offline { return nil }
        if let area = naming.area(id: block.areaID) { return area.name }
        return block.appName == nil ? nil : Area.unassignedName
    }

    /// One row per area and project (area → project order of "Today"): total, share of the area, the time per
    /// activity and the most frequent permanent topics. Counts all active foreground and meeting time, private
    /// areas included.
    public static func projectSummaryCSV(
        _ overview: AreaOverview, areas: [Area], projects: [Project] = [], topicLimit: Int = 5, options: Options = Options()
    ) -> String {
        let naming = Naming(areas: areas, projects: projects)
        var csv = CSVWriter(options: options)
        var header = ["Area", "Type", "Counts as", "Project", "Total (s)", "Total (min)", "Share of area (%)"]
        for activity in ActivityType.allCases {
            let name = TimeModelLabels.name(of: activity)
            header += ["\(name) (s)", "\(name) (min)"]
        }
        header.append("Topics")
        csv.header(header)

        for areaNode in overview.tree(topicLimit: .max) {
            guard case let .area(areaID) = areaNode.kind else { continue }
            let area = naming.area(id: areaID)
            for projectNode in areaNode.children {
                guard case let .project(projectName) = projectNode.kind else { continue }
                var cells = [
                    csv.text(area?.name ?? Area.unassignedName),
                    csv.text(area.map { TimeModelLabels.name(of: $0.kind) }),
                    csv.text(area.map { TimeModelLabels.name(of: $0.productivity) }),
                    csv.text(naming.project(projectName) ?? TimeModelLabels.noProject),
                ]
                cells += csv.duration(projectNode.time)
                cells.append(csv.decimal(projectNode.share * 100, digits: 1))
                var byActivity: [ActivityType: TimeInterval] = [:]
                var topics: [String: (display: String, time: TimeInterval)] = [:]
                for activityNode in projectNode.children {
                    guard case let .activity(activity) = activityNode.kind else { continue }
                    byActivity[activity, default: 0] += activityNode.time
                    for topicNode in activityNode.children {
                        guard case let .topic(topic) = topicNode.kind else { continue }
                        let key = AreaOverview.fold(topic)
                        topics[key] = (topics[key]?.display ?? topic, (topics[key]?.time ?? 0) + topicNode.time)
                    }
                }
                for activity in ActivityType.allCases { cells += csv.duration(byActivity[activity] ?? 0) }
                let topTopics = topics.values
                    .sorted { $0.time != $1.time ? $0.time > $1.time : $0.display < $1.display }
                    .prefix(topicLimit)
                    .compactMap { TopicSanitizer.persistent($0.display) }
                cells.append(csv.text(topTopics.isEmpty ? nil : topTopics.joined(separator: ", ")))
                csv.row(cells)
            }
        }
        return csv.text
    }

    /// Quotes a field if it contains the delimiter, a quote, CR or LF (RFC 4180); quotes are doubled.
    public static func escape(_ field: String, delimiter: Character = ";") -> String {
        let needsQuotes = field.contains { $0 == delimiter || $0 == "\"" || $0 == "\n" || $0 == "\r" || $0 == "\r\n" }
        guard needsQuotes else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
