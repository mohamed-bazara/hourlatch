import Foundation
import TrackerCore
@testable import TrackerTimeModel

/// Synthetic ``DayTimeline``s built directly from blocks (no segments), for the insights tests.
/// Days are counted from Monday 19 Oct 2026 (offset 0); offset -7 is the Monday of the week before.
enum Synth {
    typealias F = Fixture

    struct BlockSpec {
        var from: String
        var to: String
        var state: TimeState
        var app: Fixture.App?
        var project: String?
        var organization: String?
        var activity: ActivityType?
    }

    static func block(
        _ from: String, _ to: String, _ state: TimeState,
        app: Fixture.App? = nil, project: String? = nil, organization: String? = nil, activity: ActivityType? = nil
    ) -> BlockSpec {
        BlockSpec(from: from, to: to, state: state, app: app, project: project, organization: organization, activity: activity)
    }

    static func work(_ from: String, _ to: String, project: String? = "Client A", organization: String? = "Agency",
                     activity: ActivityType = .implementation, app: Fixture.App = F.vsCode) -> BlockSpec {
        block(from, to, .work, app: app, project: project, organization: organization, activity: activity)
    }

    static func meeting(_ from: String, _ to: String, project: String? = "Client B", organization: String? = "Products") -> BlockSpec {
        block(from, to, .meeting, app: F.zoom, project: project, organization: organization, activity: .meeting)
    }

    static func distraction(_ from: String, _ to: String, _ app: Fixture.App = F.youTube) -> BlockSpec {
        block(from, to, .distraction, app: app)
    }

    /// The tracking day `offset` days after Monday 19 Oct 2026.
    static func day(_ offset: Int) -> DateInterval {
        DayBoundary.interval(containing: F.date(2026, 10, 19 + offset, 12), boundaryHour: 3, calendar: F.calendar)
    }

    /// "HH:mm" on tracking day `offset`; hours < 3 belong to the next calendar morning, "27:00" is the
    /// boundary at the end of the day.
    static func time(_ offset: Int, _ text: String) -> Date {
        let parts = text.split(separator: ":").map { Int($0)! }
        let nextMorning = parts[0] < 3 || parts[0] >= 24
        let calendarDay = 19 + offset + (nextMorning ? 1 : 0)
        let hour = parts[0] >= 24 ? parts[0] - 24 : parts[0]
        return F.date(2026, 10, calendarDay, hour, parts.count > 1 ? parts[1] : 0, parts.count > 2 ? parts[2] : 0)
    }

    /// A timeline with a summary derived from the blocks like the real builder does it.
    /// - Parameter until: End of the evaluated range ("HH:mm") for a running day; `nil` = complete day.
    static func timeline(_ offset: Int, _ specs: [BlockSpec], until: String? = nil, contextSwitches: Int = 0) -> DayTimeline {
        let day = day(offset)
        let blocks = specs.map { spec in
            TimelineBlock(
                start: time(offset, spec.from), end: time(offset, spec.to), state: spec.state,
                appName: spec.app?.name, bundleID: spec.app?.bundleID, domain: spec.app?.domain,
                projectName: spec.project, organization: spec.organization, activityType: spec.activity
            )
        }
        var summary = DaySummary(contextSwitches: contextSwitches)
        var totals = TotalsAccumulator()
        for block in blocks {
            summary.durations[block.state, default: 0] += block.duration
            switch block.state {
            case .distraction:
                summary.distractionCount += 1
                summary.distractionTime += block.duration
            case .pause:
                summary.pauseCount += 1
                summary.pauseTime += block.duration
            case .away:
                summary.awayCount += 1
                summary.awayTime += block.duration
            case .meeting:
                summary.meetingCount += 1
            case .work:
                summary.longestFocus = max(summary.longestFocus, block.duration)
            default:
                break
            }
            if block.state == .work || block.state == .meeting {
                summary.workStart = summary.workStart ?? block.start
                summary.workEnd = block.end
                totals.addProjectTime(
                    project: block.projectName, organization: block.organization,
                    activity: block.activityType ?? .other, duration: block.duration
                )
            }
        }
        summary.totalWork = summary.duration(of: .work) + summary.duration(of: .meeting)
        summary.projectTotals = totals.projectTotals
        let evaluatedUntil = until.map { time(offset, $0) } ?? day.end
        return DayTimeline(day: day, evaluatedUntil: evaluatedUntil, blocks: blocks, summary: summary)
    }

    /// A day without work (weekend).
    static func freeDay(_ offset: Int) -> DayTimeline {
        timeline(offset, [block("10:00", "11:00", .offDuty, app: F.whatsApp)])
    }

    /// Simple work day: one work block (Client A) from `start` to `end`.
    static func simpleDay(_ offset: Int, _ start: String, _ end: String) -> DayTimeline {
        timeline(offset, [work(start, end)])
    }
}
