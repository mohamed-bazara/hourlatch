import Foundation
import Testing
import TrackerCore
@testable import TrackerTimeModel

@Suite("RangeSummaryBuilder")
struct RangeSummaryTests {
    typealias F = Fixture

    func timeline(dayOffset: Int, _ segments: [(Int, Int, Fixture.App, Classification)]) -> DayTimeline {
        let day = DayBoundary.interval(
            containing: F.date(2026, 10, 19 + dayOffset, 12), boundaryHour: 3, calendar: F.calendar
        )
        let built = segments.map { startHour, endHour, app, classification in
            ActivitySegment(
                start: F.date(2026, 10, 19 + dayOffset, startHour), end: F.date(2026, 10, 19 + dayOffset, endHour),
                bundleID: app.bundleID, appName: app.name, domain: app.domain, classification: classification
            )
        }
        return DayTimelineBuilder(settings: TrackerSettings()).build(day: day, segments: built, presence: [], now: day.end)
    }

    @Test("Days are summed up with per-day rows and project totals over the range")
    func aggregates() throws {
        let monday = timeline(dayOffset: 0, [
            (9, 12, F.vsCode, F.work(project: "Client A")),
            (12, 13, F.youTube, F.entertainment),
            (13, 15, F.vsCode, F.work(project: "Client B")),
        ])
        let tuesday = timeline(dayOffset: 1, [(8, 10, F.vsCode, F.work(project: "Client B"))])
        let wednesday = timeline(dayOffset: 2, [(20, 21, F.youTube, F.entertainment)])

        let range = RangeSummaryBuilder().build([wednesday, monday, tuesday])
        #expect(range.days.map(\.day.start) == [monday.day.start, tuesday.day.start, wednesday.day.start])
        #expect(range.range?.start == monday.day.start)
        #expect(range.range?.end == wednesday.day.end)
        #expect(range.workDayCount == 2)
        #expect(range.totalWork == 7 * 3600)
        #expect(range.averageWorkPerWorkDay == 3.5 * 3600)
        #expect(range.pauseCount == 1)
        #expect(range.longestFocus == 3 * 3600)
        #expect(range.duration(of: .offDuty) == 3600)

        let projects = range.projectTotals
        #expect(projects.map(\.projectName) == ["Client B", "Client A"])
        #expect(projects.first?.total == .hours(4))
        #expect(projects.first?.time(for: .implementation) == .hours(4))
        #expect(projects.first?.organization == "Agency")

        #expect(range.appTotals.first?.bundleID == "com.microsoft.VSCode")
        #expect(range.appTotals.first?.total == .hours(7))
        #expect(range.domainTotals.first?.total == .hours(2))
        #expect(range.categoryTotals["coding"] == .hours(7))
    }

    @Test("Empty input and duplicate days")
    func edgeCases() {
        #expect(RangeSummaryBuilder().build([]) == RangeSummary())
        let day = timeline(dayOffset: 0, [(9, 10, F.vsCode, F.work())])
        let range = RangeSummaryBuilder().build([day, day])
        #expect(range.days.count == 1)
        #expect(range.totalWork == 3600)
    }
}
