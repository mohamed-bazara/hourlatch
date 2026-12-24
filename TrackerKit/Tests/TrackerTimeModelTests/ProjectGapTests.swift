import Foundation
import Testing
import TrackerCore
@testable import TrackerTimeModel

@Suite("Short unassigned gaps between work on the same project")
struct ProjectGapTests {
    private static func project(_ name: String = "Beispiel A", area: Int64 = 1) -> Classification {
        AreaRollupTests.c(Fixture.work(), area: area, project: name)
    }

    /// Unassigned like Finder by its built-in rule.
    private static let open: Classification = {
        var result = Fixture.work()
        result.scope = .unknown
        result.organization = nil
        result.projectName = nil
        result.areaID = nil
        result.source = .builtInRule
        return result
    }()

    private func fill(_ segments: [ActivitySegment], threshold: TimeInterval = 300) -> [String?] {
        var settings = TrackerSettings()
        settings.projectGapThreshold = threshold
        return DayTimelineBuilder(settings: settings, areas: AreaRollupTests.areas).fillingProjectGaps(segments).map(\.classification.projectName)
    }

    private func around(_ middle: [ActivitySegment], until: String = "10:03", after: Classification = project()) -> [ActivitySegment] {
        [Fixture.segment("09:00", "10:00", Fixture.vsCode, Self.project())] + middle + [Fixture.segment(until, "11:00", Fixture.notion, after)]
    }

    @Test("3 minutes of Finder between work on project A belong to A")
    func fills() {
        let segments = around([Fixture.segment("10:00", "10:03", Fixture.finder, Self.open)])
        #expect(fill(segments) == ["Beispiel A", "Beispiel A", "Beispiel A"])
        let day = Fixture.day
        let timeline = DayTimelineBuilder(settings: TrackerSettings(), areas: AreaRollupTests.areas)
            .build(day: day, segments: segments, presence: [], now: day.end)
        #expect(timeline.summary.allocations.allSatisfy { $0.areaID == 1 && $0.projectName == "Beispiel A" })
        #expect(timeline.summary.totalWork == 7_200)
    }

    @Test("Too long, another project, another area or no return: stays unassigned; 0 switches it off")
    func limits() {
        let finder = [Fixture.segment("10:00", "10:03", Fixture.finder, Self.open)]
        #expect(fill(around([Fixture.segment("10:00", "10:06", Fixture.finder, Self.open)], until: "10:06"))[1] == nil)
        #expect(fill(around(finder, after: Self.project("Beispiel B")))[1] == nil)
        #expect(fill(around(finder, after: Self.project(area: 2)))[1] == nil)
        #expect(fill(Array(around(finder).dropLast()))[1] == nil)
        #expect(fill(around(finder), threshold: 0)[1] == nil)
        let detour = [
            Fixture.segment("10:00", "10:01", Fixture.finder, Self.open),
            Fixture.segment("10:01", "10:02", Fixture.mail, Self.project("Beispiel B")),
            Fixture.segment("10:02", "10:03", Fixture.finder, Self.open),
        ]
        #expect(fill(around(detour)) == ["Beispiel A", nil, "Beispiel B", nil, "Beispiel A"])
    }

    @Test("Private time, reviewed time and privacy zones are never filled; a short glance does not interrupt")
    func protected() {
        var zone = Self.open
        zone.isPrivacyZone = true
        #expect(fill(around([Fixture.segment("10:00", "10:03", Fixture.whatsApp, Fixture.privateUse)]))[1] == nil)
        #expect(fill(around([Fixture.segment("10:00", "10:03", Fixture.finder, zone)]))[1] == nil)
        var reviewed = Fixture.segment("10:00", "10:03", Fixture.finder, Self.open)
        reviewed.reviewed = true
        #expect(fill(around([reviewed]))[1] == nil)

        let mixed = [
            Fixture.segment("10:00", "10:01", Fixture.finder, zone),
            Fixture.segment("10:01", "10:02", Fixture.finder, Self.open),
            Fixture.segment("10:02", "10:03", Fixture.whatsApp, Fixture.privateUse),
        ]
        #expect(fill(around(mixed)) == ["Beispiel A", nil, "Beispiel A", nil, "Beispiel A"])
    }

    @Test("Projects of a distracting area fill nothing")
    func distractingArea() {
        let watching = Self.project("Other Personal Media", area: 4)
        #expect(fill([
            Fixture.segment("09:00", "10:00", Fixture.youTube, watching),
            Fixture.segment("10:00", "10:03", Fixture.finder, Self.open),
            Fixture.segment("10:03", "11:00", Fixture.youTube, watching),
        ])[1] == nil)
    }
}
