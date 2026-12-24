import Foundation
import Testing
import TrackerCore
@testable import TrackerTimeModel

/// Area lane, tree and period rollups of the new "Today" and "Week" (docs/11, step 5).
@Suite("Area rollups")
struct AreaRollupTests {
    static let areas = AreaTimeModelTests.areas // Agency 1, Products 2, Personal Hobbies 3, Personal Media 4

    static func c(_ base: Classification, area: Int64?, project: String? = nil, topic: String? = nil) -> Classification {
        AreaOverviewTests.classification(base, area: area, project: project, topic: topic)
    }

    static func timeline(_ segments: [ActivitySegment], day: DateInterval = Fixture.day) -> DayTimeline {
        DayTimelineBuilder(settings: TrackerSettings(), areas: areas)
            .build(day: day, segments: segments, presence: [], now: day.end)
    }

    // MARK: Area lane

    @Test("The area lane merges adjacent time of one area across apps and leaves gaps where nothing ran")
    func areaLaneMerges() {
        let timeline = Self.timeline([
            Fixture.segment("09:00", "10:00", Fixture.vsCode, Self.c(Fixture.work(), area: 1, project: "Website")),
            Fixture.segment("10:00", "10:30", Fixture.terminal, Self.c(Fixture.work(), area: 1)),
            Fixture.segment("10:30", "11:00", Fixture.notion, Self.c(Fixture.work(), area: 2)),
            // Gap 11:00–13:00 (offline).
            Fixture.segment("13:00", "14:00", Fixture.vsCode, Self.c(Fixture.work(), area: nil)),
        ])
        let spans = timeline.areaSpans
        #expect(spans.count == 3)
        #expect(spans[0].areaID == 1)
        #expect(spans[0].start == Fixture.t("09:00"))
        #expect(spans[0].end == Fixture.t("10:30"))
        #expect(spans[0].projectName == "Website")
        #expect(spans[0].state == .work)
        #expect(spans[1].areaID == 2)
        #expect(spans[2].areaID == nil)
        #expect(spans[2].start == Fixture.t("13:00"))
        // The work block 09:00–11:00 spans two areas; the block names the dominant one.
        let block = timeline.blocks.first { $0.start == Fixture.t("09:00") }
        #expect(block?.end == Fixture.t("11:00"))
        #expect(block?.areaID == 1)
    }

    @Test("A short absorbed distraction takes the area of the surrounding work, in lane and allocations")
    func absorbedInheritsArea() {
        let timeline = Self.timeline([
            Fixture.segment("09:00", "10:00", Fixture.vsCode, Self.c(Fixture.work(), area: 1)),
            Fixture.segment("10:00", "10:00:40", Fixture.youTube, Self.c(Fixture.entertainment, area: 4)),
            Fixture.segment("10:00:40", "11:00", Fixture.vsCode, Self.c(Fixture.work(), area: 1)),
        ])
        #expect(timeline.areaSpans.count == 1)
        #expect(timeline.areaSpans.first?.areaID == 1)
        #expect(timeline.areaSpans.first?.duration == TimeInterval.hours(2))
        #expect(timeline.summary.allocations.allSatisfy { $0.areaID == 1 })
    }

    @Test("Meeting time counts for the meeting's area")
    func meetingArea() {
        let meeting = Self.c(Fixture.work(BuiltInCategory.meetings, activity: .meeting), area: 2, project: "Client")
        let timeline = Self.timeline([
            Fixture.segment("09:00", "10:00", Fixture.zoom, meeting),
        ])
        let meetingSpan = timeline.areaSpans.first
        #expect(meetingSpan?.areaID == 2)
        #expect(timeline.summary.allocations.first?.areaID == 2)
    }

    // MARK: Tree

    @Test("Tree: area → project → activity → topic; children add up; catch-alls last")
    func tree() {
        let timeline = Self.timeline([
            Fixture.segment("08:00", "08:20", Fixture.vsCode, Self.c(Fixture.work(), area: nil)),
            Fixture.segment("09:00", "10:00", Fixture.vsCode, Self.c(Fixture.work(), area: 1, project: "Website", topic: "Build home page")),
            Fixture.segment("10:00", "10:30", Fixture.vsCode, Self.c(Fixture.work(), area: 1, project: "Website", topic: "build home page")),
            Fixture.segment("10:30", "10:45", Fixture.mail, Self.c(Fixture.work(BuiltInCategory.communication, activity: .communication), area: 1, project: "Website")),
            Fixture.segment("11:00", "11:20", Fixture.notion, Self.c(Fixture.work(activity: .planning), area: 1)),
            Fixture.segment("20:00", "20:30", Fixture.youTube, Self.c(Fixture.entertainment, area: 4, topic: "Music theory")),
        ])
        let projects = [Project(id: 7, name: "Website", areaID: 1, createdAt: Fixture.day.start)]
        let overview = AreaOverview(timelines: [timeline], projects: projects, areas: Self.areas)
        let tree = overview.tree()
        #expect(tree.map(\.kind) == [.area(1), .area(4), .area(nil)])
        let total = tree.reduce(0) { $0 + $1.time }
        #expect(total == TimeInterval.minutes(175))
        #expect(abs(tree.reduce(0) { $0 + $1.share } - 1) < 0.0001)

        let agency = tree[0]
        #expect(agency.time == TimeInterval.minutes(125))
        #expect(agency.children.map(\.kind) == [.project("Website"), .project(nil)])
        #expect(agency.children.reduce(0) { $0 + $1.time } == agency.time)
        let website = agency.children[0]
        #expect(website.share == TimeInterval.minutes(105) / TimeInterval.minutes(125))
        #expect(website.children.map(\.kind) == [.activity(.implementation), .activity(.communication)])
        // Topics fold case.
        let topics = website.children[0].children
        #expect(topics.count == 1)
        #expect(topics.first?.kind == .topic("Build home page"))
        #expect(topics.first?.time == TimeInterval.minutes(90))
        #expect(Set(tree.flatMap { [$0.id] + $0.children.map(\.id) }).count == 7)
    }

    @Test("Today's tree and Areas & Projects agree on a day's area totals")
    func treeMatchesOverview() {
        let timeline = Self.timeline([
            Fixture.segment("09:00", "10:00", Fixture.vsCode, Self.c(Fixture.work(), area: nil, project: "Website")),
            Fixture.segment("10:00", "11:00", Fixture.vsCode, Self.c(Fixture.work(), area: 1)),
        ])
        let projects = [Project(id: 7, name: "Website", areaID: 2, createdAt: Fixture.day.start)]
        let overview = AreaOverview(timelines: [timeline], projects: projects, areas: Self.areas)
        for node in overview.tree() {
            guard case .area(let id) = node.kind else { continue }
            #expect(node.time == overview.time(area: id))
        }
        #expect(overview.tree().first { $0.kind == .area(2) }?.time == TimeInterval.hours(1))
    }

    @Test("An empty day has no tree")
    func emptyTree() {
        #expect(AreaOverview().tree().isEmpty)
    }

    // MARK: Period

    @Test("Per day and area, area totals, top topics and change")
    func period() {
        let second = DateInterval(start: Fixture.day.end, duration: Fixture.day.duration)
        let monday = Self.timeline([
            Fixture.segment("09:00", "11:00", Fixture.vsCode, Self.c(Fixture.work(), area: 1, topic: "Build home page")),
            Fixture.segment("20:00", "21:00", Fixture.youTube, Self.c(Fixture.entertainment, area: 4, topic: "Music theory")),
        ])
        let tuesday = Self.timeline([
            ActivitySegment(
                start: Fixture.t("09:00").addingTimeInterval(86_400), end: Fixture.t("10:00").addingTimeInterval(86_400),
                bundleID: Fixture.vsCode.bundleID, appName: Fixture.vsCode.name, domain: nil,
                classification: Self.c(Fixture.work(), area: 2, topic: "BUILD HOME PAGE")
            ),
            ActivitySegment(
                start: Fixture.t("10:00").addingTimeInterval(86_400), end: Fixture.t("10:30").addingTimeInterval(86_400),
                bundleID: Fixture.vsCode.bundleID, appName: Fixture.vsCode.name, domain: nil,
                classification: Self.c(Fixture.work(), area: nil)
            ),
        ], day: second)
        let overview = AreaOverview(timelines: [monday, tuesday], projects: [], areas: Self.areas)

        let areas = overview.areaTimes()
        #expect(areas.map(\.areaID) == [Int64(1), 2, 4, nil])
        #expect(areas.map { $0.time } == [TimeInterval.hours(2), TimeInterval.hours(1), TimeInterval.hours(1), TimeInterval.minutes(30)])

        let days = overview.dayAreaTimes()
        #expect(days.count == 4)
        #expect(days[0].day == Fixture.day.start)
        #expect(days[0].areaID == 1)
        #expect(days[1].areaID == 4)
        #expect(days[2].day == second.start)
        #expect(days[2].areaID == 2)
        #expect(days[3].areaID == nil)
        #expect(overview.dayAreaTimes(in: second).count == 2)

        let topics = overview.topTopics()
        #expect(topics.count == 2)
        #expect(topics[0].topic == "Build home page")
        #expect(topics[0].time == TimeInterval.hours(3))
        #expect(topics[0].areaID == 1)
        #expect(topics[1].topic == "Music theory")
        #expect(overview.topTopics(limit: 1).count == 1)

        #expect(AreaOverview.change(from: .hours(2), to: .hours(3)) == 0.5)
        #expect(AreaOverview.change(from: .minutes(10), to: .hours(3)) == nil)
    }

    // MARK: Menu bar short list

    @Test("The menu bar short list keeps 'Unassigned' (>= 1 min) as the last row instead of a fourth named area")
    func shortListKeepsUnassigned() {
        let named = (1...5).map { AreaTime(areaID: Int64($0), time: .hours(Double(6 - $0))) }
        let withUnassigned = named + [AreaTime(areaID: nil, time: .minutes(20))]
        let short = AreaOverview.shortList(withUnassigned)
        #expect(short.map(\.areaID) == [Int64(1), 2, 3, nil])

        #expect(AreaOverview.shortList(named).map(\.areaID) == [Int64(1), 2, 3, 4])

        let tinyUnassigned = named + [AreaTime(areaID: nil, time: 30)]
        #expect(AreaOverview.shortList(tinyUnassigned).map(\.areaID) == [Int64(1), 2, 3, 4])

        let fewNamed = [AreaTime(areaID: 1, time: .hours(1)), AreaTime(areaID: 2, time: 20), AreaTime(areaID: nil, time: .hours(2))]
        #expect(AreaOverview.shortList(fewNamed).map(\.areaID) == [Int64(1), nil])
        #expect(AreaOverview.shortList([AreaTime(areaID: nil, time: .hours(1))]).map(\.areaID) == [nil])
    }
}
