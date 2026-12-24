import Foundation
import Testing
import TrackerCore
@testable import TrackerTimeModel

/// Hours per area and project for "Areas & Projects" (docs/11, step 3).
@Suite("Area overview")
struct AreaOverviewTests {
    static let areas = AreaTimeModelTests.areas // Agency 1, Products 2, Personal Hobbies 3, Personal Media 4

    static func classification(_ base: Classification, area: Int64?, project: String? = nil, topic: String? = nil) -> Classification {
        var copy = base
        copy.areaID = area
        copy.projectName = project
        copy.topic = topic
        return copy
    }

    static func timeline(_ segments: [ActivitySegment]) -> DayTimeline {
        DayTimelineBuilder(settings: TrackerSettings(), areas: areas)
            .build(day: Fixture.day, segments: segments, presence: [], now: Fixture.day.end)
    }

    @Test("Allocations count private and distracting time, not only work")
    func allocationsIncludePrivateTime() {
        let timeline = Self.timeline([
            Fixture.segment("09:00", "10:00", Fixture.vsCode,
                            Self.classification(Fixture.work(), area: 1, project: "Website", topic: "Build home page")),
            Fixture.segment("20:00", "21:00", Fixture.youTube,
                            Self.classification(Fixture.entertainment, area: 4, topic: "Music theory")),
            Fixture.segment("21:00", "21:30", Fixture.notion, Self.classification(Fixture.privateUse, area: 3)),
        ])
        let byArea = Dictionary(grouping: timeline.summary.allocations, by: \.areaID).mapValues { $0.reduce(0) { $0 + $1.time } }
        #expect(byArea[1] == TimeInterval.hours(1))
        #expect(byArea[4] == TimeInterval.hours(1))
        #expect(byArea[3] == TimeInterval.minutes(30))
        let website = timeline.summary.allocations.first { $0.projectName == "Website" }
        #expect(website?.topic == "Build home page")
        #expect(website?.activity == .implementation)
    }

    @Test("The segment's area wins; the project's area fills in; unknown areas become unassigned")
    func segmentAreaWins() {
        let timeline = Self.timeline([
            Fixture.segment("09:00", "09:40", Fixture.vsCode, Self.classification(Fixture.work(), area: nil, project: "Website")),
            Fixture.segment("09:40", "10:00", Fixture.vsCode, Self.classification(Fixture.work(), area: 99, project: "Website")),
            // A shared catch-all project in another area keeps that area.
            Fixture.segment("11:00", "11:30", Fixture.vsCode, Self.classification(Fixture.work(), area: 1, project: "Website")),
            Fixture.segment("10:00", "10:30", Fixture.vsCode, Self.classification(Fixture.work(), area: 99)),
            Fixture.segment("10:30", "11:00", Fixture.vsCode, Self.classification(Fixture.work(), area: 1)),
        ])
        let projects = [Project(id: 7, name: "Website", areaID: 2, createdAt: Fixture.day.start)]
        let overview = AreaOverview(timelines: [timeline], projects: projects, areas: Self.areas)
        #expect(overview.time(area: 2) == TimeInterval.hours(1))
        #expect(overview.time(area: 1) == TimeInterval.hours(1))
        #expect(overview.time(area: nil) == TimeInterval.minutes(30))
        #expect(overview.time(project: "website") == TimeInterval.minutes(90))
        let products = overview.projectTimes(area: 2)
        #expect(products.count == 1)
        #expect(products.first?.name == "Website")
    }

    @Test("Activities, topics and weeks of a project")
    func projectDetail() {
        let timeline = Self.timeline([
            Fixture.segment("09:00", "10:00", Fixture.vsCode,
                            Self.classification(Fixture.work(), area: 1, project: "Website", topic: "Build home page")),
            Fixture.segment("10:00", "10:20", Fixture.notion,
                            Self.classification(Fixture.work(BuiltInCategory.coding, activity: .research),
                                                area: 1, project: "Website", topic: "build home page")),
            Fixture.segment("10:20", "10:30", Fixture.mail,
                            Self.classification(Fixture.work(activity: .communication), area: 1, project: "Website", topic: "Proposal")),
        ])
        let projects = [Project(id: 7, name: "Website", areaID: 1, createdAt: Fixture.day.start)]
        let overview = AreaOverview(timelines: [timeline], projects: projects, areas: Self.areas)

        let activities = overview.activities(project: "Website")
        #expect(activities.map(\.activity) == [.implementation, .research, .communication])

        let topics = overview.topics(project: "Website")
        #expect(topics.count == 2)
        #expect(topics.first?.topic == "Build home page")
        #expect(topics.first?.time == TimeInterval.minutes(80))

        let range = DateInterval(start: Fixture.day.start.addingTimeInterval(-14 * 86_400), end: Fixture.day.end)
        let weeks = overview.weeks(project: "Website", calendar: Fixture.calendar, in: range)
        #expect(weeks.count >= 3)
        #expect(weeks.last?.time == TimeInterval.minutes(90))
        #expect(weeks.dropLast().allSatisfy { $0.time == 0 })
    }

    @Test("Meetings are counted per project")
    func meetings() {
        let segments = [
            Fixture.segment("09:00", "10:00", Fixture.zoom,
                            Self.classification(Fixture.work(BuiltInCategory.meetings, activity: .meeting), area: 1, project: "Website")),
            Fixture.segment("10:00", "11:00", Fixture.vsCode, Self.classification(Fixture.work(), area: 1, project: "Website")),
        ]
        let timeline = DayTimelineBuilder(settings: TrackerSettings(), areas: Self.areas).build(
            day: Fixture.day, segments: segments, presence: [Fixture.presence(.meeting, "09:00", "10:00")], now: Fixture.day.end
        )
        let projects = [Project(id: 7, name: "Website", areaID: 1, createdAt: Fixture.day.start)]
        let overview = AreaOverview(timelines: [timeline], projects: projects, areas: Self.areas)
        #expect(overview.meetingCount(project: "Website") == 1)
        #expect(overview.time(project: "Website") == TimeInterval.hours(2))
    }

    @Test("Without segment area, a project in an archived area counts as unassigned; explicit archived areas stay")
    func archivedProjectArea() {
        let timeline = Self.timeline([
            Fixture.segment("09:00", "10:00", Fixture.vsCode, Self.classification(Fixture.work(), area: nil, project: "Website")),
            Fixture.segment("10:00", "10:30", Fixture.vsCode, Self.classification(Fixture.work(), area: 2, project: "Website")),
        ])
        var areas = Self.areas
        areas[1].isArchived = true // Products
        let projects = [Project(id: 7, name: "Website", areaID: 2, createdAt: Fixture.day.start)]
        let overview = AreaOverview(timelines: [timeline], projects: projects, areas: areas)
        #expect(overview.time(area: nil) == TimeInterval.hours(1))
        #expect(overview.time(area: 2) == TimeInterval.minutes(30))
        #expect(overview.time(project: "Website") == TimeInterval.minutes(90))
    }
}
