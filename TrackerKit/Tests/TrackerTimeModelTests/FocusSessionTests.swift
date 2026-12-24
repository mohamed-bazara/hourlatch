import Foundation
import Testing
import TrackerCore
@testable import TrackerTimeModel

@Suite("Focus sessions")
struct FocusSessionTests {
    typealias F = Fixture
    typealias S = Synth

    @Test("Only work runs of at least 25 minutes count; exactly 25 minutes is enough")
    func minimumLength() {
        let timeline = S.timeline(0, [
            S.work("09:00", "09:25"),
            S.block("09:25", "09:30", .pause),
            S.work("09:30", "09:54", project: nil),
            S.block("09:54", "09:55", .away),
            S.work("09:55", "11:00"),
        ])
        let sessions = timeline.focusSessions()
        #expect(sessions == [
            DateInterval(start: S.time(0, "09:00"), end: S.time(0, "09:25")),
            DateInterval(start: S.time(0, "09:55"), end: S.time(0, "11:00")),
        ])
        #expect(timeline.focusSessionCount == 2)
        #expect(timeline.focusSessions(minimum: 60 * 60).count == 1)
        #expect(timeline.focusSessions(minimum: 0).count == 3)
    }

    @Test("Adjacent work blocks form one session (project changes do not interrupt)")
    func adjacentBlocks() {
        let timeline = S.timeline(0, [
            S.work("10:00", "10:15"),
            S.work("10:15", "10:30", project: "Client B", activity: .meetingPrep),
        ])
        #expect(timeline.focusSessions() == [DateInterval(start: S.time(0, "10:00"), end: S.time(0, "10:30"))])
    }

    @Test("Meetings, distractions and gaps interrupt a session")
    func interruptions() {
        let timeline = S.timeline(0, [
            S.work("09:00", "09:20"),
            S.meeting("09:20", "09:50"),
            S.work("09:50", "10:10"),
            S.distraction("10:10", "10:12"),
            S.work("10:12", "10:30"),
            // gap 10:30–10:40 (synthetic data without a block)
            S.work("10:40", "11:00"),
        ])
        #expect(timeline.focusSessions().isEmpty)
        #expect(timeline.workRuns().map(\.duration) == [20, 20, 18, 20].map { $0 * 60 })
        let stats = DayStats(timeline: timeline, calendar: F.calendar)
        #expect(stats.longestFocus == 20 * 60)
        #expect(stats.longestFocusInterval == DateInterval(start: S.time(0, "09:00"), end: S.time(0, "09:20")))
    }

    @Test("Real builder: an absorbed 40-s skip does not interrupt, a 2-min distraction does")
    func withBuilder() {
        let absorbed = F.build([
            F.segment("09:00", "09:30", F.vsCode, F.work()),
            F.segment("09:30", "09:30:40", F.spotify, F.entertainment),
            F.segment("09:30:40", "10:00", F.vsCode, F.work()),
        ])
        #expect(absorbed.focusSessions() == [DateInterval(start: F.t("09:00"), end: F.t("10:00"))])

        let interrupted = F.build([
            F.segment("09:00", "09:20", F.vsCode, F.work()),
            F.segment("09:20", "09:22", F.youTube, F.entertainment),
            F.segment("09:22", "10:00", F.vsCode, F.work()),
        ])
        #expect(interrupted.focusSessions() == [DateInterval(start: F.t("09:22"), end: F.t("10:00"))])
        let stats = DayStats(timeline: interrupted, calendar: F.calendar)
        #expect(stats.longestFocus == interrupted.summary.longestFocus)
        #expect(stats.longestFocus == 38 * 60)
        #expect(stats.distractionCount == 1)
    }

    @Test("Real builder: a meeting splits work into two short runs")
    func meetingWithBuilder() {
        let timeline = F.build(
            [
                F.segment("09:00", "09:20", F.vsCode, F.work()),
                F.segment("09:20", "09:50", F.zoom, F.work(BuiltInCategory.meetings, activity: .meeting)),
                F.segment("09:50", "10:10", F.vsCode, F.work()),
            ],
            [F.presence(.meeting, "09:20", "09:50")]
        )
        #expect(timeline.focusSessions().isEmpty)
        #expect(DayStats(timeline: timeline, calendar: F.calendar).longestFocus == 20 * 60)
    }

    @Test("A running session counts with its current length")
    func runningDay() {
        let segments = [F.segment("09:00", "10:00", F.vsCode, F.work())]
        let at0940 = F.build(segments, now: F.t("09:40"))
        #expect(at0940.focusSessions() == [DateInterval(start: F.t("09:00"), end: F.t("09:40"))])
        #expect(F.build(segments, now: F.t("09:20")).focusSessions().isEmpty)
    }

    @Test("Empty and work-free days have no sessions")
    func emptyDays() {
        let empty = DayTimeline(day: F.day, evaluatedUntil: F.day.end, blocks: [], summary: .empty)
        #expect(empty.focusSessions().isEmpty)
        #expect(S.freeDay(0).focusSessionCount == 0)
        let stats = DayStats(timeline: empty, calendar: F.calendar)
        #expect(stats.longestFocus == 0)
        #expect(stats.longestFocusInterval == nil)
        #expect(!stats.isWorkDay)
    }

    @Test("The example day from docs/05 agrees with its summary")
    func exampleDay() {
        let timeline = F.build(ExampleDayTests.segments, ExampleDayTests.presence)
        let stats = DayStats(timeline: timeline, calendar: F.calendar)
        #expect(stats.longestFocus == timeline.summary.longestFocus)
        #expect(stats.totalWork == timeline.summary.totalWork)
        for session in stats.focusSessions {
            #expect(session.duration >= 25 * 60)
            #expect(timeline.blocks.contains { $0.state == .work && $0.start == session.start && $0.end == session.end })
        }
        let workBlocks = timeline.blocks.filter { $0.state == .work && $0.duration >= 25 * 60 }
        #expect(stats.focusSessionCount == workBlocks.count)
        // 04:52–06:12, 06:27–07:00, 07:03–07:37, 08:30–09:30, 10:45–12:00, 12:20–14:00, 14:04–19:00.
        #expect(stats.focusSessionCount == 7)
        #expect(stats.longestFocusInterval == DateInterval(start: F.t("14:04"), end: F.t("19:00")))
    }
}
