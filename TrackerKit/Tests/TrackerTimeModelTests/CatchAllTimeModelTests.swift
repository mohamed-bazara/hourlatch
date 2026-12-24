import Foundation
import Testing
import TrackerCore
@testable import TrackerTimeModel

@Suite("Catch-all projects in the time model")
struct CatchAllTimeModelTests {
    static let projects = [
        Project(id: 1, name: "Other", areaID: 1, isCatchAll: true, createdAt: Fixture.t("08:00")),
        Project(id: 2, name: "Other Personal Media", areaID: 4, isCatchAll: true, createdAt: Fixture.t("08:00")),
        Project(id: 3, name: "Website", areaID: 1, createdAt: Fixture.t("08:00")),
    ]

    private func timeline(meetingProjects: [(String, String, String)], before: String) -> DayTimeline {
        var segments = [Fixture.segment("09:00", "10:00", Fixture.vsCode, AreaRollupTests.c(Fixture.work(), area: 1, project: before))]
        segments += meetingProjects.map { Fixture.segment($0.0, $0.1, Fixture.notion, AreaRollupTests.c(Fixture.work(), area: 1, project: $0.2)) }
        let day = Fixture.day
        return DayTimelineBuilder(settings: TrackerSettings(), areas: AreaRollupTests.areas, projects: Self.projects).build(
            day: day, segments: segments,
            presence: [PresenceInterval(kind: .meeting, start: Fixture.t("10:00"), end: Fixture.t("11:00"))], now: day.end
        )
    }

    @Test("\"Other\" near a \"Other\" meeting is no preparation; a real project still is")
    func preparation() {
        let unrelated = timeline(meetingProjects: [("10:00", "11:00", "Other")], before: "Other")
        #expect(!unrelated.summary.allocations.contains { $0.activity == .meetingPrep })
        let related = timeline(meetingProjects: [("10:00", "11:00", "Website")], before: "Website")
        #expect(related.summary.allocations.contains { $0.activity == .meetingPrep })
    }

    @Test("A real project beats \"Other\" as the project of a meeting")
    func meetingProject() {
        let mixed = timeline(meetingProjects: [("10:00", "10:50", "Other"), ("10:50", "11:00", "Website")], before: "Website")
        #expect(mixed.blocks.first { $0.state == .meeting }?.projectName == "Website")
    }

    @Test("A short private glance inside unassigned work stays unassigned")
    func absorbedIntoUnassigned() {
        let day = Fixture.day
        let timeline = DayTimelineBuilder(settings: TrackerSettings(), areas: AreaRollupTests.areas, projects: Self.projects).build(
            day: day,
            segments: [
                Fixture.segment("09:00", "10:00", Fixture.vsCode, Fixture.work()),
                Fixture.segment("10:00", "10:01", Fixture.youTube, AreaRollupTests.c(Fixture.entertainment, area: 4, project: "Other Personal Media")),
                Fixture.segment("10:01", "11:00", Fixture.vsCode, Fixture.work()),
            ], presence: [], now: day.end
        )
        #expect(timeline.summary.allocations.allSatisfy { $0.areaID == nil && $0.projectName == nil })
        #expect(timeline.summary.allocations.reduce(0) { $0 + $1.time } == 7_200)
    }

    @Test("Exports name every catch-all \"Other\"")
    func export() {
        let timeline = timeline(meetingProjects: [], before: "Other Personal Media")
        let csv = CSVExporter.timelineCSV([timeline], naming: .init(areas: AreaRollupTests.areas, projects: Self.projects))
        #expect(csv.contains("Other"))
        #expect(!csv.contains("Other Personal Media"))
    }
}
