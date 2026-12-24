import Foundation
import Testing
import TrackerCore
@testable import TrackerTimeModel

/// The area decides work/private and distraction (docs/11); without area the category is the fallback.
@Suite("Time model with areas")
struct AreaTimeModelTests {
    static let areas: [Area] = Area.defaults(createdAt: Fixture.day.start).enumerated().map { index, area in
        var copy = area
        copy.id = Int64(index + 1) // Agency 1, Products 2, Personal Hobbies 3, Personal Media 4
        return copy
    }
    static let byID = Dictionary(uniqueKeysWithValues: areas.map { ($0.id!, $0) })

    static func with(_ classification: Classification, area: Int64?) -> Classification {
        var copy = classification
        copy.areaID = area
        return copy
    }

    @Test("Labels: area kind and productivity win over the category")
    func labels() {
        let youtubeInAgentur = Self.with(Fixture.entertainment, area: 1)
        #expect(DayTimelineBuilder.label(for: youtubeInAgentur, areas: Self.byID) == .work)

        let codingInConsumption = Self.with(Fixture.work(), area: 4)
        #expect(DayTimelineBuilder.label(for: codingInConsumption, areas: Self.byID) == .distracting)

        let codingInHobbys = Self.with(Fixture.work(), area: 3)
        #expect(DayTimelineBuilder.label(for: codingInHobbys, areas: Self.byID) == .personal)
    }

    @Test("Labels: no or unknown area falls back to the category")
    func fallback() {
        #expect(DayTimelineBuilder.label(for: Fixture.entertainment, areas: Self.byID) == .distracting)
        #expect(DayTimelineBuilder.label(for: Self.with(Fixture.work(), area: 99), areas: Self.byID) == .work)
        #expect(DayTimelineBuilder.label(for: Self.with(Fixture.entertainment, area: 1)) == .distracting)
    }

    @Test("Live state uses the same area-first rule")
    func liveState() {
        #expect(DayTimelineBuilder.state(for: Self.with(Fixture.entertainment, area: 3), areas: Self.byID) == .personal)
        #expect(DayTimelineBuilder.state(for: Self.with(Fixture.work(), area: 4), areas: Self.byID) == .distraction)
        #expect(DayTimelineBuilder.state(for: Fixture.entertainment, areas: Self.byID) == .distraction)
        #expect(DayTimelineBuilder.state(for: Fixture.privateUse, areas: [:]) == .personal)
        #expect(DayTimelineBuilder.state(for: Fixture.work(), areas: [:]) == .work)
    }

    @Test("Labels: a manual state override still wins over the area")
    func overrideWins() {
        var classification = Self.with(Fixture.work(), area: 1)
        classification.stateOverride = .pause
        #expect(DayTimelineBuilder.label(for: classification, areas: Self.byID) == .fixed(.pause))
    }

    @Test("A day: a YouTube tutorial in Agency counts as work, coding in Personal Media as distraction")
    func day() {
        let segments = [
            Fixture.segment("09:00", "10:00", Fixture.vsCode, Fixture.work(), id: 1),
            Fixture.segment("10:00", "10:02", Fixture.youTube, Self.with(Fixture.entertainment, area: 1), id: 2),
            Fixture.segment("10:04", "10:06", Fixture.vsCode, Self.with(Fixture.work(), area: 4), id: 3),
            // Short runs (≤ 5 min) between work, so a distraction is not turned into a pause or free time.
            Fixture.segment("10:02", "10:04", Fixture.vsCode, Fixture.work(), id: 5),
            Fixture.segment("10:06", "12:00", Fixture.vsCode, Fixture.work(), id: 4),
        ]
        let timeline = DayTimelineBuilder(settings: TrackerSettings(), areas: Self.areas)
            .build(day: Fixture.day, segments: segments, presence: [], now: Fixture.day.end)
        #expect(timeline.block(at: Fixture.t("10:01"))?.state == .work)
        #expect(timeline.block(at: Fixture.t("10:05"))?.state == .distraction)

        let withoutAreas = Fixture.build(segments)
        #expect(withoutAreas.block(at: Fixture.t("10:01"))?.state == .distraction)
        #expect(withoutAreas.block(at: Fixture.t("10:05"))?.state == .work)
    }
}
